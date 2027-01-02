# Portavoz 🎙

**The meeting assistant that knows who said what — without your audio ever leaving your Mac.**

Portavoz records your meetings, transcribes them live, and tells apart every voice — including yours. Built natively in Swift for Apple platforms, its default path stays on-device: Neural Engine transcription, local diarization, local search, and local summaries. Optional remote providers and private sync are explicit choices with visible receipts.

**[portavoz.app](https://portavoz.app)** · `brew install --cask johnny4young/tap/portavoz` · [Releases](https://github.com/johnny4young/portavoz/releases) · [Discussions](https://github.com/johnny4young/portavoz/discussions)

[Why Portavoz](#why-portavoz) · [How Portavoz compares](#how-portavoz-compares) · [macOS compatibility](#macos-compatibility) · [MCP & CLI quick start](#mcp--cli-quick-start) · [Benchmarks](#benchmarks) · [Models](#models) · [Build from source](#build-from-source) · [Privacy](#privacy)

[![CI](https://github.com/johnny4young/portavoz/actions/workflows/ci.yml/badge.svg)](https://github.com/johnny4young/portavoz/actions/workflows/ci.yml)
[![License: FSL-1.1-MIT](https://img.shields.io/badge/License-FSL--1.1--MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-macOS%2015%2B-lightgrey)
![Swift](https://img.shields.io/badge/Swift-6-orange)

![Today: a countdown to the next meeting with who is invited, a brief of what each person said last time, later meetings, your to-dos with who said them, and meetings to pick back up on their voice strips](assets/screenshots/today.png)

![A Portavoz meeting page: serif title, a Voices table with each person's share and turns, the summary as a lede, transcript in chapters with who spoke in the margin, and the player docked along the bottom](assets/screenshots/meeting-detail.png)

<table>
<tr>
<td width="50%"><img alt="A live recording: the running clock, live voices with their share of talk, Apuntador, the voice strip up to now, and each caption with its English translation underneath" src="assets/screenshots/recording-live-translation.png"></td>
<td width="50%"><img alt="Insights: meetings, recorded time, talk balance and open commitments for the month, a 12-week rhythm heatmap, and a bar per person for who you talk with" src="assets/screenshots/insights.png"></td>
</tr>
<tr>
<td align="center"><sub><b>Live recording</b> — original speech with its translation underneath</sub></td>
<td align="center"><sub><b>Insights</b> — your meeting life, computed on your Mac</sub></td>
</tr>
</table>

<sub>Fictional data, English UI. These four app-window screenshots are regenerated from a disposable XCUITest showcase with <code>make public-screenshots</code>; no user library or desktop content is captured.</sub>

> *Portavoz* (Spanish): the one who carries the voice — a spokesperson.

## Why Portavoz

- **Who-said-what, structurally.** Microphone and system audio are captured as separate channels: everything on your mic is *you*, by hardware truth. Remote voices are separated on-device with speaker diarization. A remembered voice or a one-to-one calendar invite names a speaker before the summary is written, labeled with its source and one-click Undo; transcript-based guesses wait as suggestions you confirm. A separately confirmed, private person link can remember that human across meetings without silently merging people who share a name.
- **On your Mac, with an activity log.** Transcription, diarization, and summaries run on-device by default. Remote providers require explicit configuration or confirmation, and each meeting's activity chip shows, without content, what stayed on your Mac and any remote-transfer attempt. Local Ollama remains visibly local, and Ollama's cloud models are refused.
- **Private when support is needed.** Export a redacted local support file without meeting text, generated output, prompts, secrets, full URLs, or paths. Stalled background work is visible in Meeting Detail and can be retried without replacing its durable safety evidence.
- **Failures tell you what to do.** Recording Start/Stop failures keep a stable support reference and route you to retry, your preserved Library audio, or private local diagnostics instead of exposing a dependency error or ending at a generic alert.
- **Bilingual by design.** Every speaker keeps the language they actually used, while summaries can independently follow the meeting or always use English or Spanish — with technical terms kept intact. Library search folds Latin accents and pairs common English/Spanish meeting terms. Ask shows exact bilingual citations immediately, then privately checks related meaning when Apple's local language assets are ready and generates an answer when Apple Intelligence is available.
- **Listen back, not just read.** A synchronized player scrolls the transcript like song lyrics, colors your turns apart from theirs on the waveform, and defaults to a reversible clear mix that removes the loudspeaker copy from your mic without rewriting the recording. Export any span or compress every channel without removing an original until all outputs verify.
- **Apuntador while you talk.** Opt-in live cards answer a factual question the room just asked, or nudge you when someone addressed you by name — on-device by default, with its state always visible.
- **Built for developers.** Action items that become GitHub/Linear issues, decision records, a local MCP server so your AI tools can ask "what did I agree to yesterday?", native Siri/Shortcuts recording, and Shortcuts automation on meeting end.
- **Open format.** Your meetings are SQLite you own, with Markdown, SRT, WebVTT, and portable `.portavoz` exports. No accounts, no lock-in.

## How Portavoz compares

*Reviewed December 31, 2026.* Category-level comparison of structural trade-offs; every Portavoz cell links to code or documented behavior in this repository.

| Capability | Portavoz | Cloud bot assistants | Free local note-takers | Voice-typing tools |
|---|---|---|---|---|
| **Local processing by default** | Yes — capture, transcription, diarization, search, and summaries stay on-device by default; remote providers are explicit opt-in ([evidence](#privacy)) | No — audio/transcripts typically process in the cloud | Usually yes (varies; some offer optional cloud) | Varies (on-device or cloud) |
| **Dedicated mic channel ("you" vs. others)** | Yes — separate `microphone.caf` and `system.caf` channels; hardware truth, no call bot ([evidence](Sources/AudioCaptureKit/RecordingSession.swift)) | Typically bot-joined or single mixed stream | Often single-stream or optional; varies by app | Mic-only (single voice) |
| **Voiceprints: encrypted & erasable** | Yes — AES-GCM at rest with Keychain-only key, explicit consent + optional expiry auto-purge, single-action delete ([store](Sources/DiarizationKit/VoiceprintStore.swift), [gallery](Sources/DiarizationKit/VoiceGallery.swift)) | Vendor-managed cloud profiles (policy varies) | Varies; some offer on-device voice recognition | Usually not applicable |
| **Speaker identity confirmation** | Yes — remembered-voice matches are suggestions by default (auto-naming opt-in); exact-name collisions prompt a chooser ([evidence](#what-you-get)) | Automatic labeling common | Varies by app | Usually not applicable |
| **Per-speaker language (ES/EN)** | Yes — auto-detect keeps each speaker's spoken language in mixed ES/EN meetings; translation notes macOS/pair limits ([evidence](Sources/TranscriptionKit/RefineTranscriptionOperationFingerprint.swift)) | Varies; often single primary language | Varies by selected model | Usually single active language per utterance |
| **Live in-call help (Apuntador)** | Yes — opt-in on-device question detection + local answers (Ollama/MLX, Apple Intelligence on macOS 26, or BYOK) ([evidence](#macos-compatibility)) | Cloud-backed live assist on select plans | Typically post-meeting only | Usually not included |
| **Per-meeting activity receipt** | Yes — content-free egress record per meeting (purpose, destination host, time; no transcript, prompt, or summary text) ([policy](Sources/PortavozCore/DataEgress.swift), [store](Sources/StorageKit/MeetingStore+PrivacyReceipt.swift)) | Typically workspace audit logs, not local per-meeting receipts | Usually not included | Usually not included |
| **Local MCP server** | Yes — stdio JSON-RPC (`portavoz-cli mcp`), no network listener ([server](Sources/IntegrationsKit/MCPServer.swift), [CLI](Sources/portavoz-cli/CLIMcp.swift)) | Usually remote/cloud API or webhook | Rare; varies by app | Rare |
| **Open format & export** | Yes — local SQLite (`DatabasePool`), Markdown, PDF, SRT, WebVTT, portable `.portavoz` bundles ([subtitles](Sources/IntegrationsKit/SubtitleExport.swift), [vault](Sources/IntegrationsKit/MarkdownVaultExporter.swift)) | Hosted workspace; export formats vary by plan | Typically Markdown/text or app-local DB | Copy/paste or plain text |
| **Account required** | No — no accounts, zero default telemetry ([evidence](#privacy)) | Usually required | Usually no (varies if cloud features used) | Varies |
| **Pricing** | Free forever (unlimited local use + 5-meeting Pro taste); optional one-time Pro ($49 Early Adopter / $69 regular, perpetual + 1 yr updates) ([evidence](#status)) | Typically per-seat subscription | Free / open-source (optional paid tiers) | Free to subscription / one-time |

<sub>Landscape note (December 2026): cloud assistants continue adding cloud-backed APIs and agent briefs, and some local note-takers now offer on-device voice recognition and newer local models. This table compares structural trade-offs by category rather than claiming competitors lack every local feature. Note: Portavoz does not claim App Sandbox ([Privacy](#privacy)), and encrypted iCloud sync remains gated on two-Mac production validation ([What you get](#what-you-get)).</sub>

## Status

**Current release: 2.6.0. Shipping and self-updating on macOS 15 Sequoia and later.** Releases from 2.6.0 onward run on macOS 15 Sequoia+ (Apple Intelligence, Apple Speech, and transcript translation require macOS 26 Tahoe+); Macs on macOS 14.4 Sonoma keep 1.2.0, and neither Sparkle nor Homebrew offers them a newer version. Global dictation moved to its own companion app (**Secreteo**) in 2.0.0 so Portavoz stays focused exclusively on meetings. Install with Homebrew or grab the notarized DMG from [Releases](https://github.com/johnny4young/portavoz/releases); updates arrive automatically via Sparkle:

```sh
brew install --cask johnny4young/tap/portavoz
```

Both the app bundle and its disk image are independently signed, notarized,
and stapled, so Homebrew extraction and direct DMG installation cross the same
Gatekeeper boundary.

Capture, live + refine transcription, on-device diarization, bilingual summaries (three local engines), audio playback, co-authoring notes, pre-meeting briefs, and the live companion are all built and measured (see below). Every feature that ships lands in the [changelog](CHANGELOG.md).

### macOS compatibility

| Capability | macOS 15 Sequoia | macOS 26 Tahoe+ |
|---|---|---|
| Dual-channel capture, live Parakeet transcription & Pyannote diarization | Yes | Yes |
| Refine & audio import (Whisper large-v3-turbo / Compact / Cohere 2.0) | Yes | Yes |
| Local search (FTS5 + bilingual expansion), playback, clips & exports | Yes | Yes |
| Local summaries via Ollama or embedded MLX (4B / 9B / 26B / 35B) | Yes | Yes |
| GitHub/Linear Issues, Obsidian/Logseq vault sync, CLI & local MCP server | Yes | Yes |
| Written answers in Ask and live Apuntador | Ollama or MLX (Apuntador also BYOK) | Also Apple Intelligence |
| Apple SpeechAnalyzer live engine & saved-transcript translation | No | Yes |

### MCP & CLI quick start

Homebrew links `portavoz-cli` onto your path. With the DMG, install it from **Settings › Automations**, which also copies a `claude mcp add` command. The server speaks stdio and opens no network listener; a client you connect can read every meeting. See [MCP client setup recipes](docs/integrations/mcp.md) for Claude Code, Claude Desktop, Cursor, Windsurf, and example prompts.

```sh
# Connect Claude Code to your local Portavoz meeting library
claude mcp add portavoz -- portavoz-cli mcp

# List meetings, or ask across them (a written answer needs Apple Intelligence)
portavoz-cli meetings list
portavoz-cli ask "what did we decide about SQLite WAL?"
```

## What you get

Everything below runs on your Mac. Grouped by what you're doing:

**Capture & transcribe**
- **Dual-channel recording & passive call detection** — your mic and the call are captured as separate channels, so *you* are known by hardware truth, not by guesswork. Call-safe raw microphone capture leaves voice processing to the meeting app; post-capture bleed filtering, device-change resilience, a low-mic nudge, and a heads-up when the incoming channel goes silent keep the recording useful without taking over the call. Portavoz also detects active calls starting in Zoom, Teams, Slack, Discord, Webex, FaceTime, or a browser — even without a calendar event — and offers a calm one-click **Record call?** banner linked to active calendar meetings with a **Mini-panel** option. A channel that captured nothing stays empty — never filled with invented text.
- **Durable before the first byte** — the meeting and its channel reservations exist before capture starts. A fresh install records immediately instead of waiting for local speech-model downloads; verified models prepare in the background, and Stop admits an exact durable recovery job when live captions were unavailable or a lane failed. Each channel records behind a recovery filename, verifies its CAF metadata, checksum, and signal health, then publishes atomically for playback. If optional live or Apuntador content is rejected, Stop retries once and then preserves the strongest valid transcript, notes, and finalized audio through a bounded recovery path. On launch, staging-only or final-only files are revalidated and restored; ambiguous copies are preserved rather than guessed at.
- **Recording failures stay actionable** — Start and Stop retain exact typed outcomes instead of forwarding raw system text. Recoverable cases offer retry or the Library; uncertain local state opens private support diagnostics and includes a stable reference you can copy.
- **Every voice stays itself** — auto-detect preserves each speaker's real language, including mixed Spanish/English meetings. Pin one transcript language only as a recovery tool for quiet or noisy audio.
- **Live captions, lyrics-style** — sub-second partials on the Neural Engine; the newest line reads big and your voice glows amber. Matching speaker bleed is collapsed into the stronger direct-system row. Scroll up and history stays sharp and still until you choose **Jump to live**. Optional **live translation** routes each turn by its own language, refreshes a long sentence while it is still growing, and renders the result in a labeled rail on the green tint; an unsupported pair stays original without blocking later supported turns.
- **Whisper refine** — prepare Turbo or Compact proactively in Settings; preparation continues after Settings closes and Refine/Import reuse the verified result. Progress says when verification may download missing artifacts, and models live in Application Support so reinstalling or updating the app bundle does not erase them. If Core ML cannot load the verified model on the preferred accelerator, Portavoz retries once on CPU before failing with both causes preserved. The cancellable maximum-quality re-pass becomes a draft you approve (never a silent overwrite), at 23–42× realtime. Automatic Refine never forces one language across the complete channel; force English or Spanish per meeting only as an explicit recovery tool.
- **Correct the reading, keep the evidence** — fix text or a speaker, split a line, explicitly merge adjacent speech, or hide noise from Meeting Detail without rewriting the accepted recording. Every change is durable and undoable, hidden lines remain recoverable, document exports use the corrected reading while preserving the original audio timeline, and Spotlight plus semantic search index corrected text through revision-aware CTEs and cache invalidation triggers. Correction provenance is opt-in.
- **Decide what Spotlight and Siri see** — in **Settings › Data & privacy**, share only titles and dates, add summaries, names and commitments (the default on new installs), or also the opening transcript lines. Exclude a sensitive meeting from its More menu or while it imports; its privacy receipt says what they see. The MCP server is separate: tools you connect to it still read every meeting.
- **Import any audio** — drag in a recording or a `.portavoz` bundle. Recordings are transcribed, diarized, and summarized like a live capture; bundles restore the remapped transcript, summary, notes, Apuntador, and validated optional audio as one all-or-nothing meeting. Large files stay off the UI thread, and failed imports clean up their staged audio instead of leaving invisible files behind.

**Understand the meeting**
- **Every voice, told apart** — on-device diarization gives each meeting speaker a stable color. Remembering another participant's voice records explicit consent and an optional expiry (expired voiceprints purge automatically on load). By default, remembered-voice matches appear as suggestions you accept with one click; automatic speaker naming by voice is opt-in in Settings (and one-to-one calendar invites with one unnamed remote voice can still name automatically with Undo). After naming someone, an explicit second action can remember the person locally; exact-name collisions open a chooser instead of merging identities.
- **Three local summary engines** — Apple Intelligence on macOS 26, Ollama, or a built-in MLX model, all supporting structured long-meeting condensation, bilingual verified `[E#]` citations, and an **Executive Brief** view (overview, decisions, and to-dos with owner and due-date chips at a glance). A clean install recommends a path that can run on that Mac; a running Ollama process counts only when it exposes a chat-capable model. Portavoz never silently substitutes a different provider when setup is incomplete. Generate Summary opens the exact setup pane when a model still needs attention. A separate Summary language setting follows the meeting or consistently writes English/Spanish, without changing the transcript. **Tabbed** so a long summary is skimmable, with one-click copy for Slack, Notion, and Email.
- **Summaries you can inspect and correct** — overviews, decisions, blockers, open questions, and action items link to the exact transcript/audio moments that support them (naming who spoke beside the timestamp), and a generated to-do names an owner only when that identity uniquely matches the meeting cast (an exact speaker label wins). Add a private correction or mark a claim unsupported without rewriting the generated text; clear erases the correction, and it travels only when you explicitly export the `.portavoz` meeting.
- **Commitments become true only when you say so** — evidence-linked action items appear in a separate confirmation inbox. Jump to the exact source, edit the wording, assign it explicitly to yourself, choose an exact confirmed person, or leave it unassigned, add a deadline only when you know it, then confirm, defer, or dismiss. Commitment Radar keeps the confirmed work together on a due-date board (Overdue through next week) with inline confirmation, shows a private advisory 90-day quality check from suggestions you actually reviewed, and can enable generic local due-date reminders only after you explicitly grant permission. The quality check never automates a decision; tapping an alert returns to Radar, while launch never prompts or polls. Generated output never becomes longitudinal user truth automatically.
- **Custom structures** — beyond the eleven built-in shapes (general, standup, 1:1, planning, interview, discovery, postmortem, retro, design/ADR, client/sales, weekly sync), author your own — a Hangout, a Quarterly Business Review — with the sections you want. They appear in every meeting's Structure menu.
- **✦ Chapters** — Portavoz finds the turning points (a long pause, a stretch that ran long) and lets you jump to them, each labeled with the line that opens it.
- **Meeting health** — talk-time, interruptions and questions per speaker, computed locally.
- **Co-authoring notes** — jot raw notes while recording; the summary weaves them in and marks the co-authored lines (▸).

**Listen back**
- **Synced player** — the transcript scrolls like song lyrics, per-channel colored waveform, **Clear playback** to suppress delayed loudspeaker bleed while preserving the original mix, **"only my voice"** to replay just your turns, skip-silence, and any span exported as an audio clip or compressed to AAC in one click. Compression verifies every channel before removing raw audio and never replaces an existing AAC file.

**Reflect & review**
- **Today** — the screen you land on: this week's numbers, the day's agenda with a **Brief** and a linked **Record** per event, the to-dos still open (check them off right there), the meetings to pick back up, and one-click questions for Ask. Everything above the fold, nothing to type.
- **Insights** — scope your meeting life to this week/month/year, see **who you talk with and how much** (amber = you, grey = them), your talk balance, a 12-week rhythm heatmap, and open commitments — all local.
- **🪞 Post-meeting mirror** (opt-in) — a private card at the end of a real meeting: your numbers next to your usual average, measured, never judged.
- **Actionable recovery** — Meeting Detail tells you when local processing is active or exhausted, preserves the audio/transcript already saved, and offers one safe retry. Settings can save a redacted diagnostics JSON locally; Portavoz never uploads it.
- **⌘K — ask your week** — a Spotlight-style palette over any view: instant accent-insensitive English/Spanish results as you type, optional local semantic recall, and a full on-device answer with speaker-attributed citation chips ("who said it", timestamp, and **Play moment**) plus ready follow-up prompts.

**Fits your workflow**
- **Proactive Apuntador & live signals** — on-device question detection runs via Portavoz's bundled `NaturalLanguage`/CoreML model (no Apple Intelligence required), while live answers run on Apple Intelligence, Ollama, embedded MLX, or opt-in BYOK with past-meeting memory recall. A calm single-slot signal strip flags spoken commitments, decisions, language switches, talk balance, and calendar wrap-ups without visual clutter; one-click **Decision / Action / Question** markers (`⌃⇧D/A/Q`) stamp anchored notes; and live translation plus Apuntador cards stay reachable from both the floating HUD and the menu bar. In review, each saved card separates the exact question moment from the transcript passages cited by a context answer.
- **Menu-bar resident** — recording state, live Apuntador cards, one-click record and ask, and your next calendar meeting, with the window closed.
- **Pre-meeting briefs** from your calendar, with verifiable citations, and recordings born with the real event name.
- **Review suggestions that wait for you** — optional titles, uncertain speaker names, summary structures, and summary retries are admitted against one meeting revision, stay inert until you accept them, expose a tiny dismiss action, and never make a failed rename look saved.
- **Developer glue** — review-first action items → **GitHub Issues** and **Linear Issues** directly from Meeting Detail, a local **MCP server** so your AI tools can ask "what did I agree to yesterday?", installed with the app (Settings › Automations puts `portavoz-cli` on your path and copies the `claude mcp add` command; Homebrew links it for you), a native **Start recording** action in the Shortcuts action picker (add it once to a custom Shortcut for reliable Spotlight/Siri invocation on macOS), plus Shortcuts automation on meeting end.

**Own your data**
- **Open format** — a WAL-mode SQLite file (`DatabasePool`) you own, canonical Markdown, opt-in automatic **Markdown / Obsidian vault sync** (preserving your own notes outside Portavoz's managed markers), diarized SRT/WebVTT subtitles, and portable `.portavoz` bundles. Full-library backup reads one consistent snapshot, shows partial progress honestly, resumes safe interrupted work after relaunch, and publishes Markdown without replacing existing files; per-meeting bundles optionally include audio, and **trash** restores meetings before automatic purge after 30 days. No accounts, no lock-in.
- **iCloud sync that asks first** *(production field validation pending)* — optionally sync encrypted meeting text and portable metadata through your private iCloud database. Future changes and the existing library are separate choices; the existing-library pass yields to active recording and resumes from a durable checkpoint. Settings always shows this Mac's real state. Audio, local paths, voiceprints, secrets, and embeddings never sync, and Pause/Remove never delete your local meetings or remote records. The two-Mac field validation matrix is still open, so treat sync as new.
- **Activity chip** — every meeting explains whether tracked processing stayed on your Mac, a remote transfer was attempted, or iCloud acknowledged an encrypted private copy. It shows purpose, destination host, and time but no copied transcript, prompt, notes, summary, or action-item text. Upgraded libraries state the exact date tracking began instead of guessing about older activity.

## Benchmarks

Measured on a MacBook Pro **M4 Max, 36 GB, macOS 26** (July 2026). Everything below runs **on-device** — no network. Numbers are reproducible with the dev CLI; run them on your own machine and audio.

| Stage | Engine | Measured | Reproduce |
|---|---|---|---|
| **Live transcription** | Parakeet TDT 0.6B v3 (int8, ANE) | first partial **1.1 s**; finalization lag p50 **0.07 s** / p95 **0.68 s** | `portavoz-cli bench-live --file meeting.wav` |
| **Live under batch load** (M2 criterion) | Parakeet live + Whisper batch in parallel | end-to-end p95 **0.53 s** (target < 2 s) | `portavoz-cli bench-m2 --batch-file meeting.wav` |
| **Refine (quality pass)** | Whisper large-v3-turbo (WhisperKit) | **23–42× realtime** | `portavoz-cli transcribe --file meeting.wav` |
| **Diarization** | pyannote community-1 + WeSpeaker (FluidAudio) | **DER 7.6%** on an AMI sample | `portavoz-cli der --file meeting.wav --reference truth.rttm` |
| **Summary** | Foundation Models (on-device, 3B) | structured summary **3.8 s** after meeting end | `portavoz-cli summarize --file meeting.wav` |
| **Dual-channel drift** | AVAudioEngine + Core Audio tap | **4 ms** over 30 min (target < 50 ms) | 30-min `portavoz-cli record --system` |
| **Library search at 100k segments** | SQLite FTS5 + term-level RRF | exact p95 **30.99 ms**; lexical Ask p95 **66.89 ms**, down from 111.19 ms | `scripts/run-scale-baseline.sh` |
| **Semantic retrieval at 100k segments** | `SemanticVectorPackCache` (`Float16` pack + exact `Float32` rerank, v64 cache invalidation) | July BLOB baseline: wall/CPU p95 **90.22/91.26 ms**, down from 325.41/328.43 ms; **8.42 MiB** incremental footprint | `scripts/run-semantic-scale-baseline.sh` |
| **Waveform, 56-minute dual-channel recording** | stateless bucket spans + Accelerate | first wall/CPU **109.25/94.81 ms**; repeat p95 **70.11/71.33 ms**, down from 747.53/754.79 ms | `portavoz-cli bench-waveform --mic microphone.caf --system system.caf` |
| **Meeting Detail at 5k segments** | scoped GRDB read + SwiftUI | core read p95 **16.27 ms**; health p95 **9.94 ms**; first content **91.87 ms** with no measured hang | `make install && scripts/run-detail-ui-baseline.sh` |

> The semantic row above is the accepted July baseline. With local-internal
> `mmap` enabled on the Tahoe reference host, D346 measured **73.92/74.50 ms**
> wall/CPU p95 across three stable runs (and **63.53/64.54 ms** in the Aug 9
> `perf-ledger`); without `mmap`, exact scans run around **140 ms**. Cross-host
> 8 GB / 16 GB evidence and the algorithmic `O(n)` limit remain tracked in
> [T5](docs/GAPS.md).

An alternate live engine, Apple's **SpeechAnalyzer** (macOS 26), is benchmarked head-to-head against Parakeet in [docs/specs/02-transcription.md](docs/specs/02-transcription.md#speechanalyzer-spike-m12d25--status-and-findings-jul-2026): both stay under 1 s p95; Parakeet keeps the finalization-latency crown, SpeechAnalyzer wins on zero-download and rich volatile captions.

> Reproduce a live run yourself (`--engine speech` must run inside the app bundle — the Speech daemon won't answer an unbundled process):
> ```sh
> portavoz-cli bench-live --file your-meeting.wav --engine parakeet --seconds 60
> Portavoz.app/Contents/MacOS/portavoz-app --bench-live your-meeting.wav --seconds 60   # SpeechAnalyzer
> ```

### Models

Downloaded on first use and verified against pinned SHA-256 checksums (`portavoz-cli models download` / `verify`). Recording never waits for that first download: audio starts immediately and a complete transcript is recovered from the finalized channels when the model becomes ready. Readiness is role-specific: durable first-pass transcription loads Parakeet only; Refine prepares Whisper only and acquires pyannote later as degradable speaker attribution; external-audio Import also never loads Parakeet as a side effect. Whisper Turbo and Compact can also be prepared explicitly in Settings before the first Refine; one app-scoped lifecycle keeps integrity checks and install/delete operations coherent, continues preparation after Settings closes, and lets Refine/Import join or reuse verified results. None of the models phone home after download.

| Model | Role | On-disk | Min RAM |
|---|---|---|---|
| Parakeet TDT 0.6B v3 (int8) | live transcription | ~483 MB | 4 GB |
| Whisper large-v3-turbo | refine (quality) | ~1.6 GB | 8 GB |
| Whisper large-v3 (626 MB variant) | refine on low disk | ~626 MB | 6 GB |
| pyannote + WeSpeaker | diarization | ~14 MB | 2 GB |
| Qwen3.5 4B (MLX, 4-bit) | optional embedded summaries (Compact) | ~3 GB | 8 GB |
| Qwen3.5 9B (MLX, 4-bit) | optional embedded summaries (Balanced) | ~6 GB | 16 GB |
| Gemma 4 26B MoE (MLX, 4-bit) | optional embedded summaries (Large) | ~15 GB | 48 GB |
| Qwen3.5 35B MoE (MLX, 4-bit) | optional embedded summaries (Maximum) | ~20 GB | 64 GB |

## Architecture

Swift 6 (strict concurrency), SwiftUI, and a modular SwiftPM package with twelve
library products (`PortavozCore`, ten Kits, and `PortavozCLIKit`). Most Kits
depend only on `PortavozCore`; the few cross-Kit edges are listed in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#current-module-graph).

| Module | Responsibility |
|---|---|
| `PortavozCore` | Shared domain types, content-free egress policy, privacy receipts, and platform-neutral capability ports |
| `ApplicationKit` | Product workflows and policy: recording, post-capture processing, Ask, summaries, import/export, backup, speaker naming, and read contracts |
| `PlatformKit` | Apple platform adapters: Keychain, microphone authorization, file bookmarks |
| `ModelStoreKit` | Curated model registry, SHA-256-pinned downloads, verified installs |
| `AudioCaptureKit` | Call-safe mic capture plus per-app Core Audio process taps, crash-safe CAF writer |
| `TranscriptionKit` | Parakeet live and first-pass transcription, Whisper Refine, task routing, scheduler |
| `DiarizationKit` | Speaker separation (pyannote/CoreML), who-said-what attribution, voice enrollment |
| `IntelligenceKit` | Summaries (Foundation Models / Ollama / embedded MLX / BYOK), action items, live Apuntador |
| `AudioPlaybackKit` | Synchronized player, reversible clear mix, waveform, clip export, AAC transcode |
| `StorageKit` | GRDB/SQLite schema (migrations listed in [the storage spec](docs/specs/05-storage.md)), FTS5, durable jobs, provenance, privacy receipts, scoped read models |
| `IntegrationsKit` | Markdown/PDF/SRT/WebVTT export, GitHub/Linear/Gist publishing, EventKit, MCP protocol, private iCloud sync, the outbound network gateway |
| `PortavozCLIKit` | CLI parsing, terminal and stdio MCP presentation, benchmarks, CLI composition |

The macOS app and `portavoz-cli` are thin composition roots: SwiftUI views and CLI
commands enter `ApplicationKit` workflows, which own policy; capability Kits own
engines, storage, and integrations. For details read, in order:
[ARCHITECTURE.md § Current module graph](docs/ARCHITECTURE.md#current-module-graph)
→ the [domain spec](docs/specs/README.md) for the area you touch →
[DECISIONS.md](docs/DECISIONS.md) for why.

## Build from source

Requires **Xcode 26.6+ / Swift 6.3** with the full Xcode toolchain (targeting **macOS 15.0 Sequoia+**). Building with the default `EmbeddedMLX` trait also requires Xcode's Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`); pass `--disable-default-traits` to build and test without embedded MLX.

```sh
git clone https://github.com/johnny4young/portavoz.git
cd portavoz
# If `xcode-select -p` is not inside Xcode.app:
# export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build

# Build the app bundle and open it on a fictional library:
scripts/make-app.sh
open dist/Portavoz.app --args -use-temp-store -seed-showcase
```

Quit an installed Portavoz first: this build shares its identity and settings.
`-use-temp-store` keeps meetings in a temporary store; without it the build opens
your real library. The bundle supplies the Info.plist that macOS capture needs.

Models download on first use; see [Models](#models) for disk and RAM needs. To
prepare them explicitly, run `swift run portavoz-cli models download`. Optional
remote providers are configured in the app; keep API keys in its Keychain-backed
settings, never in tracked files. No remote provider is required for the local
path.

For contributor checks and UI test selection, read [CONTRIBUTING.md](CONTRIBUTING.md).
For the source map, start with [Architecture](#architecture), the focused
[domain specs](docs/specs/README.md), and the remaining [validation gaps](docs/GAPS.md).

Distributed as a notarized DMG with Sparkle auto-updates, plus the Homebrew cask above (tap: [johnny4young/homebrew-tap](https://github.com/johnny4young/homebrew-tap)).

## Privacy

Audio, transcripts, summaries, and voice embeddings stay on-device by default. API keys live in the Keychain, never in the database or preferences. Apuntador BYOK sends only an explicitly enabled knowledge question; OpenAI-compatible summaries send their declared transcript/notes/glossary material only after the user selects that provider. Both cross one policy-checked gateway that distinguishes provable loopback from remote destinations. Explicit Gist, GitHub Issue, and Linear Issue publishing cross the same boundary with separate document/action-item classifications and consent. The gateway validates metadata, persists an immutable content-free attempt, blocks redirects, and only then hands bytes to URLSession; if the receipt cannot be stored, the transfer does not start. Meeting Detail renders those attempts beside generation provenance and marks pre-v7 history as only partially covered. Model downloads are checksum-verified. The MCP server communicates exclusively over process stdio with no network listener. See [SECURITY.md](SECURITY.md) for the full commitments and how to report a vulnerability, and the [5-minute privacy verification guide](docs/VERIFY-PRIVACY.md) to audit sockets, SQLite egress logs, and diagnostics yourself.

The current Developer ID distribution uses Hardened Runtime and notarization,
but **does not claim App Sandbox**. A signed sandbox/control probe showed that a
one-line entitlement change would split today's app/CLI/MCP data and custom
recording-folder behavior. D78 keeps the accurate boundary until a reversible
feature-parity migration also proves capture, updates, and automation.

## Contributing

Bug reports, platform quirks, hardware benchmark reports, and focused pull
requests are welcome — start with [CONTRIBUTING.md](CONTRIBUTING.md) or join
[GitHub Discussions](https://github.com/johnny4young/portavoz/discussions).
Follow the [Code of Conduct](CODE_OF_CONDUCT.md), and report vulnerabilities
through the private process in [SECURITY.md](SECURITY.md). Privacy is
non-negotiable and we are licensed under FSL-1.1-MIT (no GPL code ports).

## License

[FSL-1.1-MIT](LICENSE) (Functional Source License, Version 1.1 — converts to MIT two years after each version is made available; releases through v2.4.0 remain MIT).

---

### Spanish-speaking users

Portavoz started from a real need: Spanish-speaking developers living in English-language meetings. Bilingual summaries, a technical glossary that respects real-world Spanglish (`deploy`, `PR`, `rollback`), and live translated captions are part of the implemented experience described above.
