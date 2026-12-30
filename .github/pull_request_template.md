<!-- Keep PRs focused. Open an issue first for large changes (see CONTRIBUTING.md). -->

## Summary

<!-- What changes, in plain words. Why now. -->

## Screenshots

<!-- Before and after, seed data only, no PNGs in the branch: `scripts/pr-evidence.sh [--publish] <PR> <run-id>`. "None: no visible change" if so. -->

## Gates

<!-- Same-repo PR CI runs Linux gates (hygiene, lint, scope, gate); fork PRs also run macOS build-and-test. Run Swift/UI checks locally before merge. -->

| Gate | Result |
|---|---|
| `make check-pr` / strict tests | |
| Lint and hygiene | |
| UI (`make test-ui-changed-fast`) | <!-- run and deferred to nightly, or "N/A: no UI change" --> |
| Review | |
| Hosted CI | |

## How to test

<!-- Step by step: disposable launch (`-use-temp-store -seed-demo`), edge cases, language switch, exact commands. -->

## Risk and rollback

<!-- What can break, and the revert or flag. -->

## Stack

<!-- Base and next, or "Base: main". -->

## Checklist

- [ ] `scripts/run-swift-tests.sh -Xswiftc -warnings-as-errors` (default traits; part of `make check-pr`) passes locally.
- [ ] `swiftlint lint --strict --no-cache` and `scripts/check-repository-hygiene.sh` pass.
- [ ] Conventional Commit title (`feat:`, `fix:`, `docs:`…).
- [ ] No audio/transcripts/summaries leave the device without an explicit, visible opt-in.
- [ ] No code ported from GPL/AGPL projects (patterns are fine, code is not).
- [ ] Tracked docs updated where behavior changed (`docs/` — architecture, spec, GAPS, or DECISIONS as applicable).
- [ ] `CHANGELOG.md` entry added if this is user-visible (short, catchy, end-user language).
- [ ] `make install` run if this changes the app UI (maintainers; it needs the signing identity).
- [ ] UI changes include stable `accessibilityIdentifier`s, updated `Localizable.xcstrings` entries, Before/After screenshots, and selectors from `make test-ui-changed-fast UI_BASE=origin/main`.
- [ ] No local plans, ticket files, result bundles, generated projects, ad-hoc screenshots, private tracker keys, or agent-session names are tracked.
