# Releasing Portavoz

The end-to-end recipe for cutting a public release: a notarized DMG that
updates existing users via **Sparkle** and new users via **Homebrew**. Written
from the real flow (v0.1.0 → v2.3.0, twenty releases). Follow it top to bottom.

Distribution is direct-download only (no App Store) — decision D10/D20.

## Code-ready candidate versus public distribution

A code-ready 1.0.0 milestone is distinct from executing this public-distribution
recipe. Its automated tests, complete English UI, code review and resource evidence
must be real and source-bound. Human/account/hardware-dependent observations
may remain in the explicit follow-up backlog in [GAPS.md](GAPS.md); do not mark
them passed or call the complete certification scorecard green. This milestone
does not grant permission to merge, notarize, tag or publish. Public artifacts
still require actual signing, capability and distribution verification; a local
Dev signature or a code-ready summary is not a substitute.

## Routine release, step by step

Every public release since 1.0.0 followed this path: the pre-flight gates,
`make-release.sh`, the artifact checks, then publishing on the author's OK. The
candidate-automation, source-integration and physical qualification receipts
described later were not produced for those releases; run them only when the
author asks for the full scorecard. An agent can follow this section top to
bottom; the numbered sections below hold the detail behind each step.

1. **Agree the version.** Minor when the dated CHANGELOG entries since the last
   tag (`git tag --list 'v*' | sort -V | tail -1`) add features, patch when they
   only fix. The author confirms the version before anything is built.
2. **Open the preparation PR**, titled `chore(release): prepare <version>`,
   from a worktree on `origin/main`. It changes three files:
   - `CHANGELOG.md`: a `## <version> — <Month D, YYYY>` section above the
     previous release, a one-line bold tagline, then four to six grouped
     bullets that merge the dated entries since the last tag (emoji + name +
     what it gives you). The appcast embeds this section.
   - `README.md`: the `**Current release: <version>.` status line.
   - `site/index.html`: both spans of `release-kicker`, `Portavoz <version> ·
     <tagline>` in Spanish and English.
   - **First release built at the macOS 15 floor (D722) only:** flip the
     released-floor copy from Tahoe to Sequoia in the same PR — the README
     platform badge and status line, both `site/index.html` requirement spans
     (keeping the 1.2.0 link for macOS 14.4 Sonoma only), and the two tests that
     pin them (`test_readme_badge_names_the_released_floor`,
     `test_readme_states_the_released_macos_26_floor`).

   Check it with `scripts/check-repository-hygiene.sh` (it fails while the
   kicker names another version than the top release heading) and
   `node scripts/release_notes.mjs --changelog CHANGELOG.md --version
   <version> --output <scratch>/notes.html`. Merge it by squash when its CI is
   green. **Its merge commit is the release commit.**
3. **Prove the release commit.**
   - The `CI` push run on that commit is green (Linux hygiene + lint only: the release-prep PR changes only `CHANGELOG.md`, `README.md` and `site/**`, so neither it nor the push run builds on macOS; the Swift proof is the last code PR's `build-and-test` plus the nightly ancestor check below, or dispatch `gh workflow run ci.yml --ref main` before tagging).
   - Full UI catalog (`ui-nightly.yml` has no daily cron — dispatch it manually on demand): run `node scripts/verify_nightly_for_release.mjs` at the release
     commit after `git fetch origin` (D721). It passes when the release commit is
     on `origin/main` and the newest `ui-nightly.yml` run on `main` is finished
     and green for that exact commit, OR for an ancestor whose only diff to
     the release commit is release-metadata/site files (`CHANGELOG.md`,
     `README.md`, `site/**`). Otherwise dispatch
     `gh workflow run ui-nightly.yml --ref main` (the workflow has no inputs)
     and wait until `node scripts/verify_nightly_for_release.mjs` exits 0.
   - The app launches on macOS 15 (D746): dispatch
     `gh workflow run sequoia-smoke.yml --ref main` (the workflow has no inputs)
     and wait until a run is green whose commit is the release commit. Or, on a
     Mac that has the macOS 15 virtual machine, make a fresh build in a clean
     checkout of that commit: `export PORTAVOZ_RELEASE_COMMIT="$(git rev-parse HEAD)"`,
     `scripts/make-app.sh`, `make vm-smoke-sequoia`. Both refuse an app built
     from another commit.
   - Locally, from a checkout of that commit: `swiftlint --strict`,
     `scripts/check-repository-hygiene.sh`, and the full suite. On an Xcode 27
     host the default build system fails to compile `mlx-swift`'s Metal
     sources, so run the suite as
     `scripts/run-swift-tests.sh --build-system native --scratch-path <scratch> -Xswiftc -warnings-as-errors`.
4. **Check the prerequisites** in §2: the Developer ID identity by SHA-1, the
   `portavoz-notary` profile, `~/.local/bin/generate_appcast`, and the
   provisioning profile, which the author keeps at
   `~/Library/Application Support/Portavoz Release/Portavoz.provisionprofile`.
5. **Build in a clean worktree at the release commit**, so the author's
   checkout is never touched:

   ```sh
   git worktree add --detach .claude/worktrees/release-<version> <release-commit>
   cd .claude/worktrees/release-<version>
   export PORTAVOZ_RELEASE_VERSION=<version>
   export PORTAVOZ_RELEASE_BUILD="$(date +%Y%m%d%H%M)"   # write it down
   export PORTAVOZ_RELEASE_COMMIT="$(git rev-parse HEAD)"
   export PORTAVOZ_VERSION="$PORTAVOZ_RELEASE_VERSION" PORTAVOZ_BUILD="$PORTAVOZ_RELEASE_BUILD"
   export PORTAVOZ_SIGN_IDENTITY=8C8B5B1453BB7E3CC48D78FE2D4A47AC6EBB9D17
   export PORTAVOZ_NOTARY_PROFILE=portavoz-notary
   export PORTAVOZ_PROVISIONING_PROFILE="$HOME/Library/Application Support/Portavoz Release/Portavoz.provisionprofile"
   export PORTAVOZ_POLAR_ORGANIZATION_ID="<polar-org-uuid>"
   export PORTAVOZ_POLAR_BENEFIT_ID="<polar-benefit-uuid>"
   export PORTAVOZ_POLAR_CHECKOUT_URL="https://buy.polar.sh/<checkout-slug>"
   scripts/make-release.sh "$PORTAVOZ_RELEASE_VERSION"
   ```

   Run it in the background; it ends with `Release <version> ready in
   dist/release/`. The artifacts and the dSYM land in that worktree's `dist/`.
6. **Verify the artifacts** with the three commands in "Verify the artifacts
   before publishing" (§3).
7. **Stop and ask.** Show the author the DMG's size and sha256, the proposed
   title (see "Title format") and the release notes, and wait for an explicit
   OK. Publishing is outward-facing; a permission classifier may also refuse it,
   in which case the author runs the §4 commands.
8. **Publish** (§4) on that OK. Tag the release commit explicitly,
   `git tag v<version> <release-commit>`, because `main` may have moved since.
   The GitHub release notes are Markdown: `## Highlights` with the CHANGELOG
   section's strongest bullets, `## Also in this release` with the rest, and
   the closing line *"Portavoz runs 100% on your Mac. Update from within
   Portavoz, or `brew upgrade --cask portavoz`."*
9. **Verify it is live** (§5), then keep the dSYM (§6) and remove the release
   worktree.

## 0. One-time machine setup (already done on the author's Mac)

These must exist before a release; verify them (§2) rather than re-creating:

| Requirement | What / why |
|---|---|
| **Developer ID Application cert** | in the login keychain, for codesigning |
| **Developer ID provisioning profile** | macOS Direct Distribution profile for App ID `app.portavoz.mac`, authorizing CloudKit container `iCloud.app.portavoz.mac` and Push Notifications; supplied as `PORTAVOZ_PROVISIONING_PROFILE` and embedded in the app |
| **`portavoz-notary` notarytool profile** | `xcrun notarytool store-credentials portavoz-notary` (Apple ID + app-specific password + team id) |
| **`generate_appcast`** at `~/.local/bin/generate_appcast` | Sparkle 2.11.2 binary copied from `.build/artifacts/sparkle/Sparkle/bin/generate_appcast` (fetched by SwiftPM at the pinned Sparkle version); emits `<sparkle:bundleIdentifier>app.portavoz.mac</sparkle:bundleIdentifier>` and a trailing `<!-- sparkle-signatures -->` block signed with the **`portavoz`** EdDSA key in the keychain (`--account portavoz`). Copy it again after every Sparkle bump: pre-2.11 binaries fail closed before the build in `make-release.sh`, and any other binary than the pinned one fails after the build and before notarization. |
| **`gh`** authenticated | `gh auth status` |

The Apple Developer portal is the source of truth for the restricted profile:
the explicit App ID must have iCloud/CloudKit and Push Notifications enabled,
the named container must be assigned to it, and the CloudKit production schema
must be deployed before publication. Create/download a **Developer ID** macOS
provisioning profile for that App ID; an App Store or development profile is
not a substitute for the direct-download artifact. Do not commit the profile.

Production CloudKit rejects fields its schema does not know. Deploy every new
`MeetingReplica` field before publishing a release that writes it. The encrypted
`payloadAssetKey` (Bytes) field, written for meetings over 512 KiB, must be in
the production schema before publishing any release that syncs.

Xcode's direct-distribution profile may represent its iCloud service grant as
the wildcard `*`. The release gate accepts that Apple-issued profile form while
still requiring the signed app itself to narrow the entitlement to exactly
`["CloudKit"]`, the production environment, and Portavoz's single container.

## 1. Pre-flight (repo must be clean & green)

```sh
git switch main && git pull --ff-only origin main
git status --short          # must be empty — clean any stray *.d / *.dia / *.swiftdeps first
swift test                  # green (DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test if "no such module")
swift test --filter StorageUpgradeTests # clean install + v0.6.0 library upgrade/reopen
PORTAVOZ_MODEL_TESTS=1 PORTAVOZ_TEST_WAV=<spoken EN/ES wav> \
  PORTAVOZ_TEST_CONVERSATION_WAV=<two-voice wav, 60 s or longer> \
  make test-model-gated     # Q4/T7/D380: six model classes run in Release; full skip or FluidAudio DEBUG output fails
swiftlint --strict          # 0 violations
scripts/check-repository-hygiene.sh
```

- `make test-model-gated` refuses to start without `PORTAVOZ_MODEL_TESTS=1`,
  and the Parakeet and diarization classes skip without the two spoken
  fixtures (mono 16 kHz PCM; the conversation must alternate two voices). A
  class that skips entirely still fails the target. The authoritative
  installed-model lane is candidate automation (see "Candidate-automation
  receipt" below), which generates its own public `say` fixtures and never
  inherits a private `PORTAVOZ_TEST_WAV`; run the standalone target here only
  as an early local check with fixtures of your own.
- The newest **Nightly UI** (`ui-nightly.yml`, dispatched manually on `main` — no daily cron) run on `main` must be green and cover the commit you release (D597, D601, D721):
  `node scripts/verify_nightly_for_release.mjs` must exit 0 — accepting either an
  exact `headSha` match or an ancestor whose only diff to `HEAD` is
  `CHANGELOG.md`, `README.md`, and `site/**` (the preparation PR files).
  Otherwise dispatch it (`gh workflow run ui-nightly.yml --ref main`) and wait;
  a red, queued or re-running latest nightly always blocks the release.
- **CHANGELOG.md** has every user-visible change since the last release, newest first, and a `## <version> — <date>` section for this release, committed before the build, because the appcast embeds it.
- Decide the **version** (SemVer): patch for fixes, minor for features. Last tag: `git tag --list 'v*' | sort -V | tail -1`.
- The release host's selected Xcode must pass the same strict gates as CI. Xcode 27 needs the separately downloaded Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`) because `mlx-swift` compiles Metal kernels, and a fresh Xcode needs its license accepted before `swift` runs at all. `make-app.sh` builds with SwiftPM's native build system, so Xcode 27's default never compiles those kernels itself; `scripts/build-mlx-metallib.sh` compiles them once with xcodebuild and a release stops (exit 69) before building when that metallib is missing or lacks the kernels the catalog's models need (D693). CI's Swift and UI lanes build with the toolchain's default build system instead, so CI qualifies the sources, not the shipped build graph: the release build and the `verify-app-payload.sh` check of the distributed app below are what qualify the binary's layout, resource bundles and embedded frameworks.
- On Xcode 27 the default SwiftPM build system still fails on `mlx-swift`'s Metal sources ("missing Metal Toolchain") even with the component installed, so local `swift build`, `swift test` and `scripts/run-swift-tests.sh` need `--build-system native` and, when another build system already used `.build`, a fresh `--scratch-path`. `make-app.sh` passes the flag itself (D693).
- Stray SwiftPM artifacts (`*.d`, `*.dia`, `*.swiftdeps`) sometimes leak to the repo root from an Xcode/XCUITest build — they are **not** git-ignored, so delete them before releasing.

### Reliability identity and deterministic receipt (D147)

Choose the version and build once. The same values must stamp the deterministic
receipt, release artifact, developer build used for field evidence, and final
scorecard:

```sh
export PORTAVOZ_RELEASE_VERSION=1.0.0
export PORTAVOZ_RELEASE_BUILD="$(date +%Y%m%d%H%M)"
export PORTAVOZ_RELEASE_COMMIT="$(git rev-parse HEAD)"
export PORTAVOZ_VERSION="$PORTAVOZ_RELEASE_VERSION"
export PORTAVOZ_BUILD="$PORTAVOZ_RELEASE_BUILD"
make release-reliability-deterministic
```

This command runs hygiene, warnings-as-errors build, the complete package
suite, the isolated twenty-sample Release correction-composition budget, the
isolated 1,000/10,000-meeting Release graph query budget, strict SwiftLint, 25 recording/recovery stress iterations, the exact mixed-language
policy corpus, and seven focused XCUITest journeys in English. It
writes `dist/release-readiness/deterministic.json` only after every command
passes. Do not reuse a receipt after the commit, version, or build changes.

The complete package step streams normally while retaining one owner-only,
ephemeral diagnostic log. If XCTest fails, the final summary contains only
deduplicated identifiers in `Module.Class/testMethod` form; assertion messages,
paths, transcripts, prompts, and generated output are not repeated. The log is
deleted after success, failure, or interruption, and the command returns the
original Swift test status. An unavailable identifier remains a red gate. Do
not replace that result with an unchanged retry, and do not use SwiftPM
`--xunit-output` as a substitute: on the current toolchain it does not contain
the package's XCTest inventory.

The ordinary Debug package suite characterizes the dense
8,000-segment/4,000-correction result without using wall time for admission.
Immediately afterward, the release owner runs twenty prebuilt
20,000-segment/400-correction permutations under `-c release`; nearest-rank
p95 must remain at or below 250 ms. This isolated command is the only
correction-composition timing authority in deterministic admission. Do not run
it concurrently with another performance gate, lower its sample count, convert
its red result into a retry, or infer combined UI/search performance from it.

The Debug package suite pins each graph query's statement count and never fails
on elapsed time. `make graph-scale-benchmark` runs next and is the only owner of
the graph queries' 250 ms p95 budget (D632), under the same rules.

D391 keeps this original deterministic receipt as one input rather than
pretending it covers all of 1.0. The final schema-2 scorecard also requires four
strict qualification receipts: complete candidate automation, reviewed source
integration/hosted CI, production-sync admission, and physical VoiceOver/Voice
Control on Tahoe or newer. A missing receipt is a normal release-blocking
state; do not hand-author or copy one from a neighboring commit. Pass each
receipt explicitly to the evaluator only after its owning gate or field
workflow has produced it.

### Reviewed source-integration receipt (D402)

This receipt cannot be produced from a local branch. First obtain explicit
authorization for the push/PR/merge, integrate the exact candidate through one
non-draft pull request to `main`, obtain at least one independent current human
approval of the final PR head, resolve every change request, and let the `CI`
push workflow pass on the resulting merge commit without rerunning it, and do
not dispatch `ci.yml` by hand on that commit, since a second `CI` run blocks it. A
squash or merge changes the source identity: rerun candidate automation for
that integrated commit before final admission.

While that integrated commit is still the exact current `main` head, explicitly
dispatch the read-only evidence owner from `main` in GitHub Actions with the
same release identity. The workflow checks out trusted `main`; it refuses a
side-branch dispatch, a stale ancestor, or any mismatch among the dispatch
source, checked-out HEAD, `GITHUB_SHA`, requested commit, and GitHub's current
`main` head. It only queries GitHub and uploads an artifact; it cannot push,
merge, release, or mark caller-supplied proofs pass.

```sh
gh workflow run source-integration-evidence.yml \
  -f version="$PORTAVOZ_RELEASE_VERSION" \
  -f build="$PORTAVOZ_RELEASE_BUILD" \
  -f commit="$PORTAVOZ_RELEASE_COMMIT"
```

Download the completed run's uniquely named artifact and pass its
`qualification.json` to the scorecard **without separating it from** sibling
`authority.json`. The receipt carries the authority's canonical SHA-256 and the
scorecard rejects a renamed, copied-alone, missing, or drifted pair.
Bot/self/outsider/stale/dismissed approvals, a commit outside
or behind current `main`, multiple unchanged-commit CI runs, any rerun, a
missing/failing job, or workflow metadata drift produces no receipt. Do not
weaken this by editing JSON or dispatching again for the same unchanged commit.

### Candidate-automation receipt (D392/D393)

Run this only from the clean commit intended to become the candidate. It is a
long sequential gate by design: benchmark, model, resource, and UI processes
must not contend with one another. The runner builds XCUITest once, runs the
complete English catalogue, and accepts no caller-supplied proof state.
Spanish is covered by the catalog parity unit tests, not by a UI pass.

```sh
make candidate-automation \
  PORTAVOZ_RELEASE_VERSION="$PORTAVOZ_RELEASE_VERSION" \
  PORTAVOZ_RELEASE_BUILD="$PORTAVOZ_RELEASE_BUILD"
```

The new private output directory under `dist/release-readiness/` contains the
deterministic receipt and specialized content-free artifacts. It contains
`qualification.json` only if all eight gates pass against the same full Git
commit. Do not copy that file to a new commit or edit it by hand.

The installed-model lane generates its own short spoken fixture plus four long
alternating Daniel/Paulina EN/ES turns from tracked public text. Each turn uses
an explicit voice process; the runner never treats embedded voice markup as
audio identity. It validates every mono PCM segment, joins them with exact
700 ms gaps into an owner-only 16 kHz WAV of at least 60 seconds, uses already
installed assets without downloading, withholds raw model output, and removes
all final and intermediate scratch audio afterward. Exported private
`PORTAVOZ_TEST_WAV`, conversation, real-UI-audio, waveform, or signing
variables are deliberately not inherited into candidate proof; routine
qualification never needs one of your meetings.

The performance subgate requires authoritative measurements for all twelve
automated scale/semantic/Spotlight metrics. It also requires the other thirteen
declared waveform, Instruments, and manual/real-data metrics to remain exactly
and visibly `not-measured`; this receipt does not certify those lanes. The
resource subgate selects only this Mac's accepted profile and requires three
Release samples for all nine scenarios. Additional hosts, physical hardware,
VoiceOver/Voice Control, signed distribution, production CloudKit, hosted CI,
and field evidence still follow their separate procedures below.

### Performance gate (PERF-001/PERF-008)

```sh
make perf-ledger            # scorecard in dist/perf-ledger/ledger.md; non-zero on a budget miss
```

Run it on the **named stable Mac**, not on a laptop under load and not in
hosted CI: the scorecard prints `authoritative` only when every report comes
from one release build on one Apple Silicon machine that matches the committed
baseline, and `informational` otherwise. Treat an informational scorecard as
unmeasured.

- **Exit 0** — every measured journey is inside its budget.
- **Exit 2** — regression candidates. PERF-008 wants three stable runs before
  one counts, so re-run; if it repeats, it is real.
- **Exit 1** — a journey missed its absolute budget, or a declared checkpoint
  was missing from a report. Do not release.

**Verdict withheld — unstable samples** means the metric missed its budget
while its own iterations disagreed with each other: the machine was busy, so
the number convicts nobody. Close what is competing for the CPU and measure
again; that section is the ledger refusing to guess, not a bug.

A **Comparability** line means the baseline was built with a different Swift
toolchain, or predates toolchain recording. It does not invalidate the run; it
says a delta may be codegen rather than product code, so weigh it before
blaming a commit.

The scorecard also lists the journeys this run did **not** measure — cold
start, recording memory, live lag, drift, DER, refine, summary. They need a
microphone, a real recording, or Instruments, so they stay hand-run; their
commands are in the `source` field of each metric in
`docs/evidence/perf-thresholds.json`. Reading "not measured" as "fine" is the
one mistake this ledger exists to prevent.

To move a baseline forward after an accepted improvement, copy the new report
into `docs/evidence/` and point the `baselines` map in
`docs/evidence/perf-thresholds.json` at it — a reviewable commit, never a
silent overwrite.

## 2. Verify the release prerequisites

```sh
# Notary profile works:
xcrun notarytool history --keychain-profile portavoz-notary | head -3
# Appcast signer present and the same one as the pinned Sparkle 2.11.2 (otherwise copy .build/artifacts/sparkle/Sparkle/bin/generate_appcast over it):
ls -l ~/.local/bin/generate_appcast
swift package resolve && cmp ~/.local/bin/generate_appcast .build/artifacts/sparkle/Sparkle/bin/generate_appcast
# Signing identity is valid, comes from Developer ID G2, and the profile authorizes it:
export PORTAVOZ_SIGN_IDENTITY="8C8B5B1453BB7E3CC48D78FE2D4A47AC6EBB9D17"
export PORTAVOZ_PROVISIONING_PROFILE="/absolute/path/to/Portavoz.provisionprofile"
node scripts/verify_signing_identity.mjs "$PORTAVOZ_SIGN_IDENTITY" "$PORTAVOZ_PROVISIONING_PROFILE"
```

> **GOTCHA — pass the SHA-1 hash, not the name.** During a renewal the keychain
> holds two certificates with the same name, and `codesign` then fails with
> *"ambiguous"*.

> **GOTCHA — the pinned certificate stops working on February 1, 2027 (D740).**
> `8C8B5B1453BB7E3CC48D78FE2D4A47AC6EBB9D17` comes from Apple's original
> Developer ID authority, which [expires that day](https://developer.apple.com/news/?id=w4atic4c).
> Until it is replaced, the check above and every app build with a provisioning
> profile refuse it unless `PORTAVOZ_ALLOW_LEGACY_SUB_CA=1` is exported. Releases
> already shipped keep working, because their signatures carry a secure
> timestamp. To replace it:
>
> 1. In Certificates, Identifiers & Profiles, as the Account Holder, create a
>    **Developer ID Application** certificate and select **G2 Sub-CA**.
> 2. Regenerate the Developer ID provisioning profile with the new certificate
>    and replace the local `Portavoz.provisionprofile`. An app signed by a
>    certificate its profile does not list passes notarization but cannot launch.
> 3. Run the check above with the new SHA-1, then replace the pinned hash in
>    `Makefile` and in this file, and delete `PORTAVOZ_ALLOW_LEGACY_SUB_CA`.

## 3. Build + notarize (local — nothing is public yet)

```sh
export PORTAVOZ_SIGN_IDENTITY="8C8B5B1453BB7E3CC48D78FE2D4A47AC6EBB9D17"
export PORTAVOZ_NOTARY_PROFILE="portavoz-notary"
export PORTAVOZ_PROVISIONING_PROFILE="/absolute/path/to/Portavoz.provisionprofile"
scripts/make-release.sh "$PORTAVOZ_RELEASE_VERSION"
```

`scripts/make-release.sh` (see its header) does, in order:
1. Requires an executable `generate_appcast` from the pinned Sparkle (2.11.2; older than 2.11 fails before the build, any other mismatch right after it), a base64 32-byte key in `assets/sparkle-public-key`, and a
   `## <version> — <date>` section in `CHANGELOG.md` before starting the expensive
   build. A warning, stale pre-2.11 signer, or manually omitted feed is not a release mode.
2. `make-app.sh --release --version <v> --build <YYYYMMDDHHMM>` — requires the exported release commit to match a clean `HEAD` before and after the app build, stamps it as `PortavozSourceCommit`, version-stamps, checks the signing identity against G2 and the profile before compiling (`scripts/verify_signing_identity.mjs`), embeds the supplied Developer ID profile, signs the `.app` with the exact production CloudKit/APNs entitlements, and rejects a missing, expired, or mismatched profile. Before signing it writes `dist/Portavoz.app.dSYM`, stops if that dSYM has no debug info, and strips local and debug symbols from the executable (about half its size).
3. `make-dmg.sh --skip-build` — archives and notarizes the signed app, staples
   and verifies it, packages that app into the DMG, then independently
   notarizes/staples the DMG. It mounts the result and verifies a copied-out
   app exactly as Homebrew will consume it.
4. Generates the **EdDSA-signed `appcast.xml`** (`generate_appcast --account portavoz`), then verifies the trailing `<!-- sparkle-signatures -->` Ed25519 feed signature against `assets/sparkle-public-key` before XML parsing and fails closed unless `<rss><channel>` declares `<sparkle:bundleIdentifier>app.portavoz.mac</sparkle:bundleIdentifier>` and one regular XML item has the exact version,
   build, GitHub DMG URL, DMG byte length, an EdDSA enclosure signature that
   verifies against the DMG bytes, and `sparkle:minimumSystemVersion` 15.0, so Sparkle never offers
   the update to a Mac that cannot open it (D722, D733). The item must also embed that
   changelog section, rendered by `scripts/release_notes.mjs`, as its description.
5. Renders the Homebrew **cask** with the real version + sha256.

> **Rollback note (D733):** Once the first Sparkle 2.11.0 signed-feed release ships, never restore an older unsigned release as `latest` or hand-edit `appcast.xml` (doing so invalidates the trailing feed signature). Recover from a bad release by publishing a newer signed release.

Output lands in **`dist/release/`**: `Portavoz-<version>.dmg`, `appcast.xml`, `portavoz.rb`, and `Portavoz-<version>.html`, the notes `appcast.xml` already embeds, which is not attached to the release.

The dSYM goes to **`dist/dsym/Portavoz-<version>-<build>.app.dSYM`**, outside
`dist/release/`: `generate_appcast` scans that folder, and the next release
replaces it. Keep the dSYM: crash reports from that build symbolicate only with it.

It takes several minutes (the Swift release build + Apple notarization). Run it
in the background and wait for `Release <version> ready in dist/release/`.
That message is emitted only after the appcast contract and cask rendering pass.

### Verify the artifacts before publishing

```sh
scripts/verify-distribution.sh \
  "dist/release/Portavoz-$PORTAVOZ_RELEASE_VERSION.dmg" \
  --receipt dist/release-readiness/distribution.json
node scripts/verify_release_appcast.mjs \
  --appcast dist/release/appcast.xml \
  --version "$PORTAVOZ_RELEASE_VERSION" \
  --build "$PORTAVOZ_RELEASE_BUILD" \
  --dmg "dist/release/Portavoz-$PORTAVOZ_RELEASE_VERSION.dmg" \
  --notes "dist/release/Portavoz-$PORTAVOZ_RELEASE_VERSION.html" \
  --public-key assets/sparkle-public-key
grep -E 'version |sha256 ' dist/release/portavoz.rb            # match the DMG
```

Distribution verification also runs `scripts/verify-app-payload.sh` on the
extracted copy (D535): every payload entry must be readable by the installing
account, the Apuntador classifier must be staged inside `Contents/Resources`,
and the app itself must report resolving that bundle from within its own copy.
Portavoz 1.0.0 shipped before this gate existed and fails it: its resources
resolved only on the build machine, so a clean install quit at the first
recording. The same gate requires `Contents/Helpers/portavoz-cli`, the relative
link to the app executable that serves the command-line tool, and an MCP
`initialize` answer from it against a throwaway library (D582). The cask
template's `binary` stanza links that tool into the Homebrew `bin`. It also
requires every Swift back-deployment library the executable loads through
`@rpath` to be embedded in `Contents/Frameworks` (D722), checked statically
because the release host's own `/usr/lib/swift` copy would let the launch pass.

The distribution verifier is intentionally stricter than opening the DMG. A
stapled outer image can open while a cask-extracted app has no embedded ticket
and must reach Apple's service at first launch. Never publish unless both
boundaries pass. It also decodes the app copied from the DMG and requires its
signed container/service/production/push values to match the unexpired embedded
profile exactly. The verifier requires the sealed Info.plist identity to remain
`app.portavoz.mac` and the profile's application-identifier entitlement to
equal one of its declared application-identifier prefixes, a delimiter, and
that exact bundle ID. Manual signing materializes the native macOS App ID and
developer-team entitlements from the decoded profile; the final signature must
match both. Matching legacy and namespaced profile application-identifier keys
are accepted; conflicting aliases fail closed. Distribution verification then
reads the embedded `PortavozSourceCommit` and requires that commit to match
`PORTAVOZ_RELEASE_COMMIT` before writing the receipt. This catches a restricted-
capability app that notarizes but would fail at launch, never reach the intended
container, carry a profile for another App ID, or be attributed to adjacent
source.

### First-release Data Protection Keychain migration check (D743)

Before publishing the first release that ships the Data Protection Keychain,
verify the provisioned build in a disposable macOS user account or VMPal VM
(never against the maintainer's live keychain), with `PORTAVOZ_GITHUB_TOKEN`,
`PORTAVOZ_LINEAR_TOKEN` and `PORTAVOZ_BYOK_API_KEY` unset. "Login copy" is
`security find-generic-password -s <item> -a portavoz -w ~/Library/Keychains/login.keychain-db`.
macOS keeps the old item and the app overwrites it, so expect it to exist without
the secret (`ff`, or `{}` for the license).

1. In 2.6.0, enroll your voice, remember another voice, save a GitHub token and
   activate a test license.
2. Upgrade. Both voices, the token and the license still work, and no login copy
   holds its secret.
3. Save a token with
   `printf 'test-token-1' | /Applications/Portavoz.app/Contents/Helpers/portavoz-cli secrets set-github-token`
   and again through a link such as `~/.local/bin/portavoz-cli`. The app reads each one.
4. Clear the token and relaunch: it stays cleared in the app and the CLI.
5. Downgrade to 2.6.0. It shows no GitHub token, and the voices and the license
   still work. Save a new token, upgrade, and confirm the app reads that one.
   Then clear it, and confirm both versions show none.
6. Deactivate the license, downgrade to 2.6.0, and confirm it can activate again.
7. Start a recording, lock the screen for at least two minutes, unlock and stop:
   the recording names your voice. Run `sleep 60; portavoz-cli voice status` and
   lock the screen before it reads: no Keychain error.
8. Over SSH from another Mac, `portavoz-cli voice status` reports the enrolled
   voice or a Keychain error, never a missing enrollment.
9. Install Portavoz Dev beside it. Dev shows no token, license or voice. Save and
   delete each there, and confirm the release app keeps its own.

### Local-only development versus exact-ID sync qualification (D403)

`make app`, `make install`, and XCUITest intentionally use
`packaging/portavoz-local.entitlements` when no profile is supplied. They stay
fully local and the Sync pane reports that the build is not provisioned.
`make install` verifies and registers the Dev bundle without opening it. For
disposable validation, launch explicitly with
`open -na "/Applications/Portavoz Dev.app" --args -use-temp-store`. An ordinary
manual Dev launch shares the normal default SQLite URL with release; a different
bundle identity does not isolate that library. Its tokens, license and voices are
separate from the release app (D743) and are entered once for all local builds. Do not use a normal launch to
qualify an installation or run automated tests against real data. The
temp-store launch also starts with an empty model root and reports managed
Whisper models as missing, so it validates UI and storage, not transcription.

Local builds made before D743 saved voices in `Application Support/Portavoz`. They
may include other people's voices whose agreed time has ended, and local builds
no longer open or delete them, because they may belong to the release app. If you
use the release app, remove them there in Settings. If you never installed it,
quit every Portavoz build and run:

```sh
cd ~/Library/Application\ Support/Portavoz && rm -f voiceprint.enc voiceprint.lock voice-gallery.enc voice-gallery.lock
security delete-generic-password -s app.portavoz.voiceprint-key -a portavoz
security delete-generic-password -s app.portavoz.voice-gallery-key -a portavoz
```

`make install` changes the bundle identifier to `app.portavoz.mac.dev`, so it
now rejects `PORTAVOZ_PROVISIONING_PROFILE`: a profile for the production App ID
cannot authorize that development identity.

After the exact integrated candidate exists, build the separate production-
sync qualification artifact with the same fixed release identity:

```sh
export PORTAVOZ_RELEASE_VERSION="1.0.0"
export PORTAVOZ_RELEASE_BUILD="<the fixed release build>"
export PORTAVOZ_RELEASE_COMMIT="$(git rev-parse HEAD)"
export PORTAVOZ_PROVISIONING_PROFILE="/absolute/path/to/Portavoz.provisionprofile"
export PORTAVOZ_SIGN_IDENTITY="8C8B5B1453BB7E3CC48D78FE2D4A47AC6EBB9D17"
make production-sync-qualification-app
scripts/verify-cloudkit-capabilities.sh \
  "dist/Portavoz Sync Qualification.app"
```

The builder requires a clean exact checkout, real signing identity, matching
profile, numeric build, and full source commit. It changes only the display
name, re-signs the outer app with the profile-derived App ID and Team ID, then
re-verifies signature, profile, production
capabilities, version, build, and source stamp. The bundle deliberately remains
under `dist/`. Do **not** copy it into `/Applications`, register it with
LaunchServices, or open it beside the user's notarized `Portavoz.app`; the
production-sync evidence owner executes its binary directly with isolated
scratch state. Building this artifact alone creates no CloudKit receipt and
does not close the two-Mac matrix.

### Run the staged production-sync qualification (D404)

This is an authorized physical gate, not routine local QA. Use two clean Macs,
both on macOS 26 Tahoe or newer, the same exact source commit and unchanged qualification app, production
CloudKit/APNs access, the original iCloud account on both roles, and a second
real iCloud account for role A's switch stages. Never point it at a Portavoz
library: the owner creates its fixed public EN/ES meeting under role-local
scratch storage.

On role A, initialize one empty mode-0700 workspace:

```sh
export PORTAVOZ_PRODUCTION_SYNC_WORKSPACE="$HOME/PortavozQualification/portavoz-sync-run"
make production-sync-qualification-init \
  PORTAVOZ_RELEASE_VERSION="$PORTAVOZ_RELEASE_VERSION" \
  PORTAVOZ_RELEASE_BUILD="$PORTAVOZ_RELEASE_BUILD" \
  PORTAVOZ_RELEASE_COMMIT="$PORTAVOZ_RELEASE_COMMIT"
```

The run manifest binds the main executable, outer code-resource seal, embedded
production provisioning profile, and contract digests. Copy the unchanged
`.app` and only the mode-0600 `run.json` to role B's empty
mode-0700 local workspace. Each Mac must retain its own `roles/` and `app-shell/`
directories; never copy or merge those databases. Before a cross-role stage,
copy only the required owner-written receipt named by the tracked contract into
the identical `receipts/<role>/` relative path on the other Mac, preserving
mode 0600. Then run one stage at a time:

```sh
make production-sync-qualification-stage \
  PORTAVOZ_PRODUCTION_SYNC_WORKSPACE="$PORTAVOZ_PRODUCTION_SYNC_WORKSPACE" \
  PORTAVOZ_PRODUCTION_SYNC_ROLE=a \
  PORTAVOZ_PRODUCTION_SYNC_STAGE=prepare-existing

make production-sync-qualification-status \
  PORTAVOZ_PRODUCTION_SYNC_WORKSPACE="$PORTAVOZ_PRODUCTION_SYNC_WORKSPACE"
```

Follow all 27 stages in
`docs/evidence/production-sync-qualification.json`. The owner rejects a stage
until every declared prerequisite receipt is present and valid. For the one
concurrent boundary, start role B's `await-push` after `b.receive-retry` and
leave it running. Wait until it writes `live/b-await-push.json` and prints
`production-sync await-push READY`. Copy that mode-0600 marker to the identical
relative path in role A's workspace, then run role A's `push-source` without
terminating B; do not manually refresh role B. The A receipt must consume that
marker, and a qualifying B receipt must bind the same process/host marker, a
real remote-notification wake, and the exact pushed corpus.

Six stages declare an irreducible `externalAction`. Perform it immediately
before the stage and pass that exact token as an acknowledgment; the app still
has to observe the resulting CloudKit state, so this token is never proof:

| Stage | Required physical action | Exact value |
|---|---|---|
| `a.offline-attempt` | Disable networking on role A | `disable-network` |
| `a.retry-relaunch` | Restore networking on role A | `restore-network` |
| `a.observe-signout` | Sign role A out of the original iCloud account | `sign-out-original-account` |
| `a.resume-signin` | Sign role A back into the original iCloud account | `sign-in-original-account` |
| `a.observe-account-switch` | Switch role A to the real secondary iCloud account | `switch-to-secondary-account` |
| `a.observe-account-restore` | Restore role A to the original iCloud account | `restore-original-account` |

For example:

```sh
make production-sync-qualification-stage \
  PORTAVOZ_PRODUCTION_SYNC_WORKSPACE="$PORTAVOZ_PRODUCTION_SYNC_WORKSPACE" \
  PORTAVOZ_PRODUCTION_SYNC_ROLE=a \
  PORTAVOZ_PRODUCTION_SYNC_STAGE=offline-attempt \
  PORTAVOZ_PRODUCTION_SYNC_EXTERNAL_ACTION=disable-network
```

Do not pass the variable for stages whose contract value is `none`. A missing,
wrong, or surplus acknowledgment fails before app launch.

The stage workspace must be a strict descendant of the current user's home or
the system temporary directory; do not use either root itself or an external
volume. After both local workspaces are complete, assemble a new mode-0700
evidence directory containing only the identical `run.json`,
`live/b-await-push.json`, and all 27 receipts. Do not include role databases.
From the exact clean source commit, finalize into a new output:

```sh
make production-sync-qualification-finalize \
  PORTAVOZ_PRODUCTION_SYNC_WORKSPACE="/absolute/evidence/complete-sync-run" \
  PORTAVOZ_PRODUCTION_SYNC_OUTPUT="/absolute/evidence/production-sync-authority"
```

Only the finalizer writes `authority.json` and the generic
`qualification.json`; the latter binds the canonical authority digest and the
scorecard requires the intact sibling pair. It rejects an incomplete or extra
set, broken chains, reused app processes, one physical Mac acting as both
roles, account/OS drift,
a fake account switch, zero-wake push, malformed or content-bearing receipts,
and non-owner permissions. A green unit, packaging, or XCUITest run does not
substitute for this two-Mac/account/APNs evidence.

The release and field-test profile has an expiration date and macOS evaluates
it at launch. Refresh and re-embed it before expiry; never work around a profile
failure by signing the restricted entitlements without one.

### Run the physical assistive-technology qualification (D405)

Follow [`ASSISTIVE-VALIDATION.md`](ASSISTIVE-VALIDATION.md) after candidate
automation has passed for the exact source and the unchanged Developer-ID-
signed `app.portavoz.mac.dev` bundle is available. The owner runs the public
disposable seed in English through VoiceOver and Voice Control on
a physical Tahoe-or-newer Apple-silicon Mac. It binds every ordered
human observation to the candidate, app seals, assistive technology, app
process, run-scoped host, and exact macOS build.

VoiceOver requires both the human acknowledgment and the documented
`NSWorkspace.isVoiceOverEnabled` observation. Voice Control deliberately uses
human authority only because this project has no documented public active-
state API for it. A failed checkpoint is immutable and requires a new run; it
cannot be overwritten or retried into the same green cell. Finalization writes
one new `authority.json` plus `qualification.json` pair only after both
physical cells have complete English chains. Host-scope inequality is not
physical-hardware attestation, and deterministic XCUITest does not replace the
human VoiceOver/Voice Control observation.

### Assemble the fail-closed reliability scorecard

Install the candidate-stamped developer build and collect the protocol-2
packages in [`FIELD-VALIDATION.md`](FIELD-VALIDATION.md). The release contract
requires built-in speaker/mic and AirPods on macOS 26, plus
callback-recovery, long-call, model-cold-start, and mixed-language packages.
Every package must report the exact release version and build above.

```sh
make release-reliability \
  PORTAVOZ_RELEASE_VERSION="$PORTAVOZ_RELEASE_VERSION" \
  PORTAVOZ_RELEASE_BUILD="$PORTAVOZ_RELEASE_BUILD" \
  PORTAVOZ_RELEASE_COMMIT="$PORTAVOZ_RELEASE_COMMIT" \
  PORTAVOZ_QUALIFICATION_RECEIPT_ARGS='\
    --qualification-receipt /path/to/candidate-automation.json
    --qualification-receipt /path/to/source-integration/qualification.json
    --qualification-receipt /path/to/production-sync-authority/qualification.json
    --qualification-receipt /path/to/assistive-technology-authority/qualification.json' \
  PORTAVOZ_FIELD_EVIDENCE_ARGS='
    --field-evidence /path/to/built-in-tahoe
    --field-evidence /path/to/airpods-tahoe
    --field-evidence /path/to/callback-recovery
    --field-evidence /path/to/long-call
    --field-evidence /path/to/model-cold-start
    --field-evidence /path/to/mixed-language'
```

Review `dist/release-readiness/scorecard/readiness.md`. It must contain all 25
schema-2 cells, name the exact artifact digest, and say **PASS**.
Missing, failed, incomplete, not-observed, stale-version, stale-build, and
stale-commit evidence blocks publication. The scorecard is content-free and
owner-only; it is ignored release evidence, not a tracked substitute for
`docs/GAPS.md`.

## 4. Publish (outward-facing — get an explicit OK first)

**The author prefers to review the built DMG + notes and give an explicit "OK"
before this step.** Stop after §3, show the artifacts, then run §4 on approval.

```sh
git push origin main                                   # if main has unpushed commits
git tag v<version> && git push origin v<version>

gh release create v<version> \
  dist/release/Portavoz-<version>.dmg \
  dist/release/appcast.xml \
  --title "Portavoz <version> — <catchy phrase>" \
  --notes-file <release-notes.md>

gh workflow run update-cask.yml -f tag=v<version>      # bumps johnny4young/homebrew-tap
```

- **Attach BOTH** the DMG and `appcast.xml`. Sparkle fetches the appcast from
  `releases/latest/download/appcast.xml`, and `update-cask.yml` refuses a DMG
  that the release's signed appcast does not match, so it works from v2.6.0 on.
  The appcast links to `releases/latest/download/Portavoz-<version>.dmg`; the
  cask links to `releases/download/v<version>/Portavoz-<version>.dmg`.
- **Cask rollback**: `update-cask.yml` refuses a version older than the tap's.
  To roll back, revert the commit in `johnny4young/homebrew-tap`.
- **Tap deploy key**: `TAP_DEPLOY_KEY` belongs in the `homebrew-tap` environment,
  limited to `main`, with no repository-level copy.
- **Cloudflare token**: `CLOUDFLARE_API_TOKEN` belongs in the `cloudflare-pages`
  environment, limited to `main` and `v*` tags, with no repository-level copy.
  Without the tag rule, publishing a release cannot redeploy the site.
- **Release notes**: compile from the CHANGELOG entries added since the previous
  tag (`git log v<prev>..HEAD`). A "Highlights" list, then "Also in this
  release", ending with *"runs 100% on your Mac. Update from within Portavoz, or
  `brew upgrade --cask portavoz`."*
- **Site kicker & DMG size**: point both language spans of `release-kicker` in
  `site/index.html` at the new version and title. Hygiene fails while it names
  a version other than the top release heading in `CHANGELOG.md`. Publishing
  the release redeploys the site from `main`, and every deploy rewrites the
  `data-release-dmg-size` labels from the `releases/latest` DMG. Refresh the
  committed labels with `node scripts/sync_site_release.mjs --from-github-release latest`.
- **Dictation ratchet**: the 2.0 README and site edits remove dictation copy, so
  hygiene fails until `fnm exec -- node scripts/dictation_ratchet.mjs --write`
  lowers `scripts/dictation_ratchet_baseline.json` in the same commit.

### Title format — keep it consistent

`Portavoz <version> — <lowercase, catchy phrase>`. The dash is an em dash (`—`).

| Tag | Title |
|---|---|
| v2.3.0 | Portavoz 2.3.0 — sharper briefs, live signals, your tools |
| v2.2.0 | Portavoz 2.2.0 — who said it, everywhere |
| v2.1.0 | Portavoz 2.1.0 — voices first, on paper |
| v2.0.0 | Portavoz 2.0.0 — all about your meetings |
| v1.5.1 | Portavoz 1.5.1 — lighter on your Mac |
| v1.5.0 | Portavoz 1.5.0 — download a model once |
| v1.1.0 | Portavoz 1.1.0 — less noise, one place for everything |
| v1.0.1 | Portavoz 1.0.1 — recording starts on every Mac |
| v1.0.0 | Portavoz 1.0.0 — today's agenda, yesterday's answers |
| v0.7.0 | Portavoz 0.7.0 — live help, safer recordings |
| v0.6.0 | Portavoz 0.6.0 — the Companion remembers, and you choose what it hears |
| v0.5.1 | Portavoz 0.5.1 — custom structures, and the call on AirPods |
| v0.5.0 | Portavoz 0.5.0 — a new look, and a mirror |
| v0.4.0 | Portavoz 0.4.0 — safety nets and sharper gestures |
| v0.3.0 | Portavoz 0.3.0 — your meetings, portable |
| v0.2.0 | Portavoz 0.2.0 — lives on your Mac, not just in its window |
| v0.1.0 | Portavoz 0.1.0 — knows who said what, locally |

Every published title: `gh release list --limit 50`.

## 5. Verify it's live

```sh
gh release view v<version> --json assets -q '[.assets[].name] | join(", ")'   # appcast.xml, Portavoz-<version>.dmg
gh run watch <cask-run-id> --exit-status                                        # update-cask workflow succeeds
curl -s https://raw.githubusercontent.com/johnny4young/homebrew-tap/main/Casks/portavoz.rb | grep -E 'version |sha256 '
curl -sIL https://github.com/johnny4young/portavoz/releases/download/v<version>/Portavoz-<version>.dmg | grep -i '^HTTP'  # 200
```

Existing users now see Sparkle's "Update available"; Homebrew users can
`brew upgrade --cask portavoz`.

### Reproduce the Homebrew extraction boundary

After the cask workflow is live, install to a disposable app directory instead
of replacing the maintainer's release app:

```sh
APPDIR="$(mktemp -d)"
brew install --cask --appdir="$APPDIR" johnny4young/tap/portavoz
codesign --verify --deep --strict --verbose=2 "$APPDIR/Portavoz.app"
xcrun stapler validate "$APPDIR/Portavoz.app"
spctl -a -vvv -t exec "$APPDIR/Portavoz.app"
HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew uninstall --cask --force portavoz
```

The two variables keep Homebrew from removing unrelated orphaned formulae on the
release host when the throwaway cask is uninstalled.

The release criterion is one additional clean-machine launch on macOS 26
Tahoe with no previous Portavoz app or Homebrew receipt. If it fails, preserve
the exact output from
`brew install --verbose --debug --cask johnny4young/tap/portavoz`; do not infer
a packaging cause from a paraphrased alert.

## 6. Keep the dSYM

`dist/dsym/Portavoz-<version>-<build>.app.dSYM` is the only way to symbolicate
crash reports from that build; rebuilding the same commit yields another UUID.
Copy it off the machine right after publishing. The author keeps one folder per
release in iCloud Drive, under this path:

`Portavoz/Símbolos de crash (dSYM)/<version> — build <build>/`

Each folder holds the dSYM and an `info.txt` with the version, build, full
commit and tag, the arm64 UUID (`dwarfdump --uuid <dSYM>`) and the release URL.
When the release was built in a worktree, also copy the dSYM into the main
checkout's ignored `dist/dsym/` before removing the worktree.

## Undo a bad release

```sh
gh release delete v<version> --yes
git push --delete origin v<version>
git tag -d v<version>
```
Then fix and re-run from §3. (The cask bump is a separate commit in the tap repo;
revert it there if it already landed.)

## Hard rules

- **NEVER touch `/Applications/Portavoz.app`** — the author's notarized release
  copy; it updates only via Sparkle/Homebrew. The dev app is
  `/Applications/Portavoz Dev.app` (`make install`).
- No AI co-authorship trailers in the tag, release, or commit messages.
