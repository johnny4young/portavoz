# AGENTS.md

Portavoz: a privacy-first meeting assistant for Apple platforms, built with Swift 6 + SwiftUI. This file is only the minimal operating guide — **project knowledge lives in `docs/`, not here**.

## At the start of every session

Durable public knowledge lives in `docs/`; the repository roadmap and completed
migration execution ledger are explicit local-only exceptions.

1. **Current architecture and engineering rules**: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) describes only the implemented system and migration status.
2. **As-built technical knowledge**: [docs/specs/](docs/specs/README.md) — 8 domain specs (capture, transcription, diarization, intelligence, storage, app, interfaces, quality) written from the real code. Read the spec for the area you will touch BEFORE editing it.
3. **Canonical active backlog**: [docs/GAPS.md](docs/GAPS.md) owns unresolved product work and field validation; [docs/IOS.md](docs/IOS.md) retains deferred iOS design contracts.
4. As needed: [docs/DECISIONS.md](docs/DECISIONS.md) (binding decisions), [docs/PRODUCT.md](docs/PRODUCT.md) (vision, competitive map, FREE/PRO), and [docs/RELEASING.md](docs/RELEASING.md) (the full release recipe — build/notarize/publish steps, commands, gotchas, title format).

## At the end of a significant session

New knowledge goes to its durable home: implemented structure -> **ARCHITECTURE.md**, runtime behavior -> the matching **spec**, weighty decisions -> **DECISIONS.md**, and unresolved limitations or field validation -> **GAPS.md**. Repository delivery status and completed migration sequencing stay in the two ignored local files. Nothing important about the shipped system should live only in the conversation.

All explanatory tracked documentation under `docs/` is written in **English**. Literal localized UI copy and bilingual transcript fixtures may remain quoted as evidence. Every architecture change updates `docs/ARCHITECTURE.md` and every other tracked document whose truth changed in that commit.

## Commands

```sh
make check-pr-local                  # fast, low-SSD local pre-PR gate (no MLX in tests, ephemeral iOS portability when needed)
make check-pr                        # full local pre-PR gate (hygiene, legacy tooling, perf ledger, swiftlint, strict tests with default traits)
make install-hooks                   # opt-in pre-push hook backed by scripts/check-pr-local.sh (bypass: SKIP_LOCAL_PREPUSH=1)
scripts/check-repository-hygiene.sh  # Bash/Node only; Node LTS line in .nvmrc
# CI additionally requires scripts/check-legacy-tooling.sh until migration completes.
swift build
swift build -Xswiftc -warnings-as-errors # production-target diagnostics only
swift test    # if it fails with "no such module": DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
scripts/run-swift-tests.sh -Xswiftc -warnings-as-errors # required before commit; same test-target diagnostics as current-SDK CI
make test-recording-stress               # 25 repeated recording/recovery runs
make test-ui-changed-fast UI_BASE=origin/main  # low-SSD local XCUITest (SwiftPM host + package-free runner, shares .build)
make test-ui-changed UI_BASE=origin/main  # local feature-level XCUITest selected from the diff
make test-ui-release                      # explicit full English release gate
make vm-smoke-sequoia                     # disposable macOS 15 launch smoke test in VMPal CoW clone (0 GB extra SSD)
```

## Verifying UI changes — XCUITest first, computer-use last

Validate UI with **XCUITest** (`make test-ui`), not by driving the screen. It is
deterministic, catches crashes/regressions, and runs headless. `Tests/PortavozUITests`
launches the real app with `-use-temp-store -seed-demo` (never touches the real
library) and asserts against `accessibilityIdentifier`s.

- **Every new interactive control gets an `accessibilityIdentifier`** in the same
  change, and a matching assertion in the relevant `*UITests.swift`. Naming: `area-thing`
  (e.g. `settings-category-intelligence`, `summary-tab-1`, `chapter-200`, `player-only-my-voice`).
- Prefer identifiers over localized text; assert seed *content* (Spanish) for data, and
  a nav category / pane title for live-localization.
- Structural UI changes (a control moving panes, a section going behind a tab) will break
  existing UI tests — that is the point; fix the test in the same commit.
- Prefer `make test-ui-changed UI_BASE=origin/main`: known presentation files
  and lower-layer files with a proven owner map to feature-level selectors;
  other lower-layer Swift files and unmapped app Swift files run the smoke
  canaries; changed English copy runs the tests that quote it plus the
  canaries; an edited UI test runs that method, the tests using an edited helper
  and the canaries; the dependency lock runs the canaries and the moved pins'
  owners; shared-harness changes add a self-test; a path with no known owner
  reports `scope-unknown`. On a dispatched run the canaries always run and candidates
  fit what remains of the job after its build; what does not fit is named as
  `ui-budget-cut` and a full-catalog dispatch owns it.
  No path selects the full catalog by itself: same-repository PR CI runs Linux
  gates only (`repository-hygiene`, `lint`, `scope`, `gate`), fork PRs keep
  `build-and-test` on macOS (skipped on site/metadata/Linux-workflow-only PRs),
  and `push: main` skips macOS entirely. Run Swift tests, UI tests, interruption
  safety (`make test-ui-interruption-safety`), and iOS portability
  (`scripts/check-ios-portability.sh`) locally before merge, or dispatch macOS
  CI on demand via `gh workflow run ci.yml --ref <branch>` (add `-f full_ui=true`
  for the complete English catalog) or `gh workflow run ui-nightly.yml --ref main`
  (no daily cron schedule).
  `make test-ui-en` and `make test-ui-release` are the explicit local full-suite gates.
  Add a test with its feature, or in `NIGHTLY_ONLY_TESTS` when a unit test owns the contract.
- XCUITest runs in English only. Spanish is covered by `LocalizationTests`: every
  visible literal is cataloged, every key has a translated Spanish value with the
  same placeholders, and Spanish may equal English only for an explicit list of
  terms. `make test-ui-es` is a manual, non-gating pass for debugging a report.
- Reach for **computer-use only as a last resort**, when XCUITest genuinely can't reach
  what you need to see (menu-bar-extra panels, a visual-only regression). Note why.
- The seed-demo meeting deliberately carries a later turn (200 s) so the detail has a
  second chapter and mic-only audio to exercise chapters + "only my voice".

## Rules for every change

- Respect the engineering rules in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): local-first privacy, FSL-1.1-MIT/no-GPL, strict Swift 6, live scheduler != batch scheduler, sha256-pinned models.
- **Licenses ([D3](docs/DECISIONS.md)):** never copy code from GPL or AGPL projects, FluidVoice and TypeWhisper (GPL-3.0) included; read them for mechanisms only. Check the license before bringing in any third-party code or dependency. If a Rust UI ever uses GPUI (Apache-2.0), never depend on or copy Zed's GPL-3.0 crates `ui`, `theme`, `editor`, `component`, `terminal` or `terminal_view`.
- **Probes share five macOS runners with every repository on the account.** A temporary or diagnostic workflow, or a dispatch used as one, always sets `timeout-minutes`; one that fans out (a matrix, repeated runs) also sets `strategy.max-parallel: 2`. Run it between 07:00 and 11:00 UTC when it can wait. Nightly, release and full-suite runs are not probes.
- Preserve every released feature through refactor work. Use incremental Strangler slices with characterization tests; a commit that introduces a feature-parity gap is not complete.
- Keep `scripts/run-swift-tests.sh -Xswiftc -warnings-as-errors` green before closing any code change. A strict `swift build` does not compile the test targets and cannot replace this gate.
- **After any UI change, reinstall the dev app with `make install`** — it installs to `/Applications/Portavoz Dev.app`. **NEVER touch `/Applications/Portavoz.app`**: that is the user's notarized release copy (it updates only via Sparkle/Homebrew). Need real recordings or the real DB for a test? COPY them to a scratch location — never operate on the release app's live data.
- A visible UI change attaches synthetic `pr-*` screenshots from its feature test
  (`attachScreenshot(of:named:)`). `scripts/pr-evidence.sh <PR> <run-id>` downloads
  them; look at each one, then add `--publish` to push them and print the markdown.
- **Every user-visible feature or fix adds one entry to [CHANGELOG.md](CHANGELOG.md)** — English, short and catchy for end users (**emoji + feature name** — what it gives you), newest first under today's date. Internal plumbing (refactors, CI, docs) gets NO entry.
- Use Conventional Commits.
- Keep private tracker IDs, sprint/agent names, local plans, tickets, reports,
  generated projects, result bundles, and ad-hoc screenshots out of tracked
  files. `scripts/check-repository-hygiene.sh` enforces this. Durable accepted
  project truth under `docs/` is tracked; `docs/ROADMAP.md` is the single
  explicit local-only planning file and must never be cited as public truth.
