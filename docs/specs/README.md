# Technical specs — how to read this folder

Portavoz **as-built** documentation: it describes what the code does TODAY, verifiable against `Sources/` and `Tests/`. Written so that any agent or human can work on the project without context from previous conversations.

## Start here

1. [README](../../README.md) — what the product does.
2. [ARCHITECTURE § Current module graph](../ARCHITECTURE.md#current-module-graph) and [§ Enforced engineering rules](../ARCHITECTURE.md#enforced-engineering-rules).
3. The one spec below for the area you will touch.
4. [GAPS](../GAPS.md) for what is known not to work yet; [DECISIONS](../DECISIONS.md) when you need the why.

## Glossary

- **Dnnn** — a numbered binding decision in [DECISIONS.md](../DECISIONS.md).
- **Tnnn / GAPS #n** — a row in [GAPS.md](../GAPS.md).
- **Mnn / Band n** — historical milestone labels; they carry no current meaning.
- **Me / S1, S2…** — the microphone speaker (always the user, by hardware truth) and the diarized remote voices before they are named.
- **Refine** — the post-meeting Whisper pass that produces a reviewable draft transcript (`RefineDraft`).
- **Apuntador** — Spanish for "prompter": the opt-in live assistant cards shown while recording.
- **Privacy receipt / egress gateway** — the content-free record written before any meeting-content network request, and the shared `DataEgressGateway` every such request crosses.
- **Characterization test** — a test that pins current behavior before a refactor. **Strangler slice** — one incremental move of a behavior behind `ApplicationKit`.
- **Ratchet** — a check that only lets a count go down (for example `scripts/dictation_ratchet.mjs`).
- **Canaries / `scope-unknown`** — the small UI-test set every PR runs, and the selector's report for a changed path with no known owner (see `AGENTS.md`).
- **`-use-temp-store` / `-seed-demo` / `-seed-showcase`** — app launch flags for a disposable library with fictional data.

## Conventions (unambiguous)

- Everything described in the regular sections **is implemented and tested**
  (`swift test`; the current exact count is maintained in
  [08-quality.md](08-quality.md), with model and platform integration cases
  gated by explicit environment variables).
- Anything NOT implemented appears only in subsections titled **"Planned (not implemented)"**, with a reference to the decision (Dxx) or milestone (Mxx) that defines it.
- Every performance figure cited was **measured** on the reference machine (MacBook Pro M4 Max, 36 GB, macOS 26) — the date and conditions accompany the figure.
- "Known limitations" are actual observed failures or risks, not hypotheses.

## Index

| Spec | Covers | Kits |
|---|---|---|
| [01-audio-capture.md](01-audio-capture.md) | Dual-channel call-safe capture, resilience, formats, configurable folder | AudioCaptureKit |
| [02-transcription.md](02-transcription.md) | Live STT (Parakeet), refine (Whisper), coalescer, vocabulary, model registry | TranscriptionKit, ModelStoreKit |
| [03-diarization-identity.md](03-diarization-identity.md) | Diarization, attribution, voiceprint, names | DiarizationKit, IntelligenceKit (naming) |
| [04-intelligence.md](04-intelligence.md) | FM/BYOK summaries, rolling summary, local RAG, embeddings | IntelligenceKit (+ ApplicationKit Ask/summary workflows) |
| [05-storage.md](05-storage.md) | SQLite schema, data contract, FTS, retention, recordings folder | StorageKit, PortavozCore |
| [06-app-macos.md](06-app-macos.md) | SwiftUI app, playback (AudioPlaybackKit), platform adapters (PlatformKit), views, flows, packaging, signing, updates | portavoz-app, AudioPlaybackKit, PlatformKit, scripts/ |
| [07-interfaces.md](07-interfaces.md) | Complete CLI, MCP server, exporters | PortavozCLIKit (portavoz-cli), IntegrationsKit |
| [08-quality.md](08-quality.md) | Test suite, harnesses, measured figures, bugs found | Tests/, scripts/ |

`ApplicationKit` workflows are described in the spec of the capability they orchestrate.

## Related documents (outside specs/)

- [../DECISIONS.md](../DECISIONS.md) — binding decisions and their rationale. The specs cite them by number.
- [../ARCHITECTURE.md](../ARCHITECTURE.md) — implemented module structure, invariants and enforced rules.
- [../PRODUCT.md](../PRODUCT.md) — vision, competitive map, FREE/PRO.
- [../IOS.md](../IOS.md) — technical breakdown of the iOS phase.
- [../GAPS.md](../GAPS.md) — gap analysis + pending field verification.
- [../FIELD-VALIDATION.md](../FIELD-VALIDATION.md) — privacy-safe real-call evidence protocol and fixture matrix.
- [../ASSISTIVE-VALIDATION.md](../ASSISTIVE-VALIDATION.md) — physical VoiceOver and Voice Control qualification protocol.
- [../RELEASING.md](../RELEASING.md) — release recipe.

The repository roadmap and completed migration execution ledger are local
maintainer state. Current public truth is reconstructed from the architecture,
decisions, these as-built specs, and the explicit unresolved gaps (D119, D289).

## Repository rules (for agents)

- Strict Swift 6; the implemented dependency graph and its enforced exceptions are documented exactly in `ARCHITECTURE.md`.
- FSL-1.1-MIT (D703); dependencies stay MIT/Apache-compatible and GPL/AGPL code is never ported. Sibling reference projects are pattern references ONLY — never copy their code.
- Keep `swift test` green before closing any task (if it fails with "no such module": `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`).
- Conventional Commits. Models are always pinned by sha256 (D15).
- All explanatory project documentation under `docs/` is English (D34). Literal localized UI copy and bilingual language-quality fixtures may remain quoted as evidence.
