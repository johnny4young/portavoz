# Contributing to Portavoz

Thanks for your interest! Bug reports, platform quirks, model benchmarks, documentation improvements, and focused pull requests are all welcome.

By participating, you agree to the [Code of Conduct](CODE_OF_CONDUCT.md). Report
security problems privately through GitHub's vulnerability-reporting form or
the process in [SECURITY.md](SECURITY.md), never through a public issue.

## Where to start

Read only what you need for the area you plan to change:

| Document | Purpose |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Implemented module graph, boundaries, and engineering rules |
| [docs/specs/README.md](docs/specs/README.md) | As-built domain specs (capture, transcription, diarization, intelligence, storage, app, CLI/MCP, quality) |
| [docs/GAPS.md](docs/GAPS.md) | Active product backlog and pending field validation |
| [docs/DECISIONS.md](docs/DECISIONS.md) | Binding architectural decisions (`Dnnn`) and rationale |

## Prerequisites & quick start

- **Xcode 26.6+ / Swift 6.3** (targeting macOS 15.0 Sequoia+). If `xcode-select -p` points at Command Line Tools, export `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- **SwiftLint** (`brew install swiftlint`) and **Node.js** matching `.nvmrc`.
- Pass `--disable-default-traits` to build and test without the embedded MLX summarizer (avoids downloading Xcode's Metal Toolchain).

```sh
# Faster local gate: hygiene, legacy tooling, perf ledger, strict SwiftLint, strict tests without MLX:
make check-pr-local

# Optional: install the pre-push hook backed by scripts/check-pr-local.sh (bypass: SKIP_LOCAL_PREPUSH=1)
make install-hooks

# Run the app on a disposable library with fictional data (never touches your real library):
scripts/make-app.sh
open -n dist/Portavoz.app --args -use-temp-store -seed-demo
```

Never test against your live release app (`/Applications/Portavoz.app`) or your production database; copy any real recordings to a scratch folder first.

## Ground rules

- **Privacy is non-negotiable.** No feature may send audio or transcripts off-device without explicit, visible user opt-in. Telemetry is opt-in only.
- **Swift 6 strict concurrency.** No `@unchecked Sendable` without a comment justifying it.
- **Keep the strict test gate green:**
  `scripts/run-swift-tests.sh -Xswiftc -warnings-as-errors` compiles and runs
  test targets; a strict production build alone does not cover them.
- **UI evidence follows impact.** Give every interactive control an
  `accessibilityIdentifier`; use `make test-ui-changed-fast UI_BASE=origin/main`
  (or `make test-ui-changed UI_BASE=origin/main`) to run the feature-level
  XCUITest selectors chosen from the diff. No path runs the complete English
  suite by itself: it runs only on a manual dispatch (`ui-nightly.yml`, or
  `ci.yml` with `full_ui`). Spanish is checked by `LocalizationTests`, not by a
  UI pass.
- **Localization & changelog.** Every user-visible string in `Sources/portavoz-app/`
  belongs in `Resources/Localization/Portavoz/Localizable.xcstrings` with a
  Spanish translation (`LocalizationTests` enforces this). Add one short,
  end-user entry under today's date in [CHANGELOG.md](CHANGELOG.md) for
  user-visible features or fixes.
- **Domain types live in `PortavozCore`**; workflows live in `ApplicationKit`.
  Kits depend on Core (`AudioPlaybackKit` on nothing), never on `ApplicationKit` or on each other, except the
  edges in the [module graph](docs/ARCHITECTURE.md#current-module-graph):
  `TranscriptionKit` and `DiarizationKit` use `ModelStoreKit`, and
  `IntegrationsKit` uses `StorageKit` and `IntelligenceKit`.
- **License hygiene:** Portavoz is published under [FSL-1.1-MIT](LICENSE) (converts to MIT two years after each version is made available). Do not port code from GPL or AGPL projects (e.g. MacParakeet) — patterns and ideas are fine, code is not. MIT/Apache sources are fine with attribution. By submitting a pull request or contribution, you grant the maintainer a perpetual, irrevocable license to use, modify, redistribute, and relicense your contribution under the MIT License as well as the project's commercial and FSL-1.1-MIT terms.
- **Explain the code, not the ticket.** Do not put private tracker keys,
  sprint names, or agent-session names in identifiers and comments. Public
  architecture decisions such as D116 are durable project references, not
  ticket IDs.
- **Keep local work local.** Agent state, scratch plans, tickets, reports,
  generated projects, result bundles, and ad-hoc screenshots are ignored.
  Durable as-built behavior and accepted decisions belong in the relevant
  reviewed document under `docs/`.

## Workflow

1. Open an issue describing the change before large PRs.
2. Branch from `main`, use [Conventional Commits](https://www.conventionalcommits.org) (`feat:`, `fix:`, `docs:`...).
3. Run `make check-pr` before pushing: it includes the default-trait strict
   tests and `scripts/check-legacy-tooling.sh`. `make check-pr-local` is the
   faster loop while iterating; it skips embedded MLX.
4. For presentation changes, run the selected evidence:

   ```sh
   make test-ui-changed-fast UI_BASE=origin/main UI_HEAD=HEAD
   ```

   Use `make test-ui-release` only for an intentional full release gate.
   For an unknown production path the selector runs the canaries and a harness
   self-test and reports `scope-unknown`, rather than skipping UI validation.
