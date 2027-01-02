# Spec 02 — Transcription (TranscriptionKit, ModelStoreKit)

Status: implemented and verified. Decisions: D7 (routing by task), D15 (sha256 pinning), D16 (live captions), D25 (multiple engines), D35 (independent language policies), D46 (external-audio import boundary), D47 (revision-fenced refine boundary), D49 (Start runtime ownership), D65 (accepted Refine transcript provenance), D70 (audio-first start and durable first-pass recovery), D71 (app-scoped proactive Whisper preparation), D73 (role-specific speech-model readiness), D103 (terminal file analysis and persisted refine workflows), D104 (application-owned post-capture execution), D113 (verified model lifecycle), D121 (bounded live hot attachment), D122 (lexical transcript and generated-output admission), D128 (explicit per-turn live-translation lanes), D130 (unhinted automatic Refine), D131 (bounded cross-channel caption admission), D148 (content-free resource measurement), D160 (pinned quality-speech runtime), D162 (pinned live-speech runtime), D169 (signal-driven bounded live translation), D173 (observational clipping evidence), D174 (bounded live-caption presentation derivations), D229 (pure correction composition policy), D230 (durable correction history without product adoption), D231 (focused Meeting Detail text/speaker correction), D232 (explicit structural correction commands), D233 (correction-aware derived-artifact lineage and invalidation), D234 (correction-aware document projection and replica convergence), D320 (structured SpeechAnalyzer and First Listen lifetime), D355 (pinned non-serving Nemotron challenger), D433 (pinned non-serving compact MLX challengers and exact live-translation admission), D516 (reviewed exact speech-engine pin), D539 (evidence-backed FluidAudio 0.15.8 upgrade), D548 (verified non-serving Silero VAD capability), D559 (explicit producer token revisions, now upstream), D692 (upstream FluidAudio 0.18.5 pin, field evidence pending).

Additional decisions: D235 (correction recovery and scale gates), D602 (offline speaker-echo measurement), D603 (speech-gated Whisper windows).

## Correction composition contract (D229)

The accepted machine transcript remains immutable. PortavozCore's
`TranscriptRowComposition` composes the readable rows over one transcript
revision (D688), so StorageKit's voice strip, brief lines and attribution read
the same rows as Meeting Detail; ApplicationKit's `ComposeTranscript` adds the
explicit raw or refined base, chapters and lineage. Corrections are typed as text replacement, speaker reassignment,
split, adjacent same-speaker/channel merge, single-row suppression, or
restoration. Each visible composed row retains the ordered accepted segment IDs
from which it was derived, and composed chapters are rebuilt from the same
rows.

Every correction's lane — text, speaker, or structure — is resolved through
`TranscriptCorrectionDomainIndex`, which indexes one history once (D300). A
restore inherits its predecessor's lane, so resolution walks the supersession
chain; doing that against a freshly grouped copy of the whole history per event
made composition quadratic in a meeting's correction count, on the interactive
path. Measured on 8 000 segments with 4 000 corrections: p95 12 749 ms before
and 185 ms after. `testDenseCorrectionHistoryComposesStablyOutsideTimedGate`
retains that dense semantic shape, exact row count, and complete composed
content equality across shuffled inputs, while an architecture
ratchet pins the two indexed passes and the isolated Release benchmark owns the
250 ms admission budget. Per-event semantics are unchanged, including which
event id a duplicate reports — the
duplicate check is deferred to the query so the refusal still names the event
that was asked about.

Composition fails closed for an unspecified base, stale revision, duplicate
correction identity, missing or repeated target, overlapping active edits,
invalid or branched supersession, a target-changing supersession, nonmonotonic
or partial split, nonadjacent/out-of-order/incompatible merge, nonlexical
replacement, provisional base row, non-finite event time, or generated row-ID
collision. Splits partition the complete source interval without gaps or
zero-duration rows; merge and supersession target order is authoritative.
Invalid inputs are admitted in correction-ID order so failure selection is
stable; source order plus `(createdAt, correction ID)` then orders valid
composition deterministically. Only the terminal event in a linear
supersession chain is active. Text and speaker attribution are independent
domains that may coexist on one source; structural edits conflict with either
domain. Restore remains in its predecessor's domain, and cyclic domain
resolution fails closed.

`TranscriptComposition` exposes both immutable accepted and composed readings.
Their lineage carries an explicit accepted/composed projection even when no
correction is active and both row arrays match. Callers must choose through
`TranscriptReadingPolicy`; an architecture allowlist admits only the composer
for direct projection choices. Meeting Detail now composes current-revision text
and speaker changes through its application read model. At the D229 boundary,
export, search, summary, generated evidence, and indexing still used accepted
material merely because corrections were supplied; D233 adopts composed summary
generation and correction-aware invalidation without silently extending the
other consumers.

## Durable correction history (D230)

`PortavozCore` owns a versioned portable correction event with meeting and base-
revision identity, ordered accepted-segment targets, a typed payload, user
author, source device, timestamps, optional tombstone, and optional superseded
event. Portable validation rejects malformed metadata, language identifiers,
operation shapes, duplicate identities, missing/branched/target-changing
supersession, and overlapping live terminals before either persistence or
envelope decoding accepts the history.

`StorageKit` persists the same values in normalized schema-v19 tables and
appends or tombstones them atomically. Undo remains a new restore event, not a
destructive rewrite. History reads include tombstones; source segment IDs remain
durable even if later accepted revisions retire those rows. A strict format-1
correction envelope makes the database layout private. Meeting aggregate format
2 carries the same ordered typed history through the existing private-sync
boundary, rejects immutable rewrites and tombstone regression, and preserves
local history when decoding a legacy aggregate that cannot contain corrections.
The focused Meeting Detail editor now writes text and speaker corrections
through an atomic ApplicationKit command. It exposes immutable original evidence
and appends domain-specific restore events for Undo. Exports adopt the composed
projection under D234; corrected-text search/index materialization and automatic
Apuntador refresh remain separate policies.

## Structural correction command (D232)

`RestructureMeetingTranscript` accepts one explicit accepted projection and its
revision. It rejects stale/composed input, missing or repeated targets,
incompatible active lanes, nonlexical or nonmonotonic splits, and unordered,
nonadjacent, cross-speaker, or cross-channel merges before persistence. The
Meeting Detail read model offers only compatible previous/next merge candidates;
the user must choose one. Every split/merge keeps its ordered accepted source
map. One bidirectional source map resolves visible rows back to immutable
accepted IDs and uses evidence timestamps to choose the correct half of a split
during playback or citation navigation. Suppression removes a row only from the
composed reading and exposes its accepted text through a hidden-evidence sheet
with durable restore.

Restore is retained in correction lineage and domain validation but does not
compose as an active edit or reserve a target lane. A restored accepted row can
therefore receive a later explicit correction without rewriting history.

## Correction revision and derived consumers (D233)

`TranscriptCorrectionRevision` identifies the effective overlay for one exact
accepted transcript revision. It is `accepted` with no active correction and a
convergent SHA-256 identity over the meeting, accepted revision, and canonical
effective event IDs otherwise. The identity is not a device-local counter and
therefore survives sync replay without inventing conflicts.

Summary and metadata generation may explicitly consume composed rows. Generated
split/merge row identities remain temporary inputs; every persisted evidence
link is mapped back to the immutable ordered accepted source IDs. Existing
summary and Apuntador artifacts retain their original transcript/correction
lineage and become stale instead of being rewritten. Search still has no
corrected-text projection: affected accepted rows are excluded from exact and
semantic retrieval until restore, while unaffected rows remain available.
Document exports compose the current correction overlay, preserve original row
times and accepted source IDs, omit summaries from a different correction
revision, and can disclose the overlay through explicit provenance. Automatic
Apuntador regeneration remains deferred. No correction starts model work
automatically.

## Correction quality and scale authority (D235)

Composition is characterized across 64 seeded permutations of accepted rows
and complete correction history. The fixture combines every supported operation
and requires exactly equivalent accepted/composed values regardless of
input order. A separate refined bilingual fixture proves that Spanish and
English remain per-row spoken-language evidence; correction composition is
never a translation step.

`TranscriptCorrectionScaleBenchmarkTests` owns the payload-free synthetic scale
fixture. `make test-correction-composition` validates its schema and dense
semantic output without wall-clock admission;
`make correction-composition-benchmark` measures twenty Release permutations
of 20,000 rows and 400 corrections, failing above 250 ms p95. The deterministic
release runner executes that command sequentially after the full package suite.
The retained Aug 2026 reference observation used the original five-sample
policy and records p50 168.85 ms and p95/max 175.20 ms. Search does not invoke
this composer and corrected text remains intentionally unmaterialized.

## Roles and engines (D7)

| Role | Engine | Status |
|---|---|---|
| Live (`liveTranscription`) | Parakeet TDT 0.6B v3 int8 (FluidAudio) | Historical p95 0.53 s; upstream 0.18.5 latency and accuracy requalification pending (GAPS) |
| Quality (`finalTranscription`) | Whisper large-v3-turbo (WhisperKit 1.2.0, exact pin) | ✅ 23–42x measured on WhisperKit 1.1.0 |
| Research-only live challenger | Nemotron 3.5 ASR Latin 1120 ms (FluidAudio) | Adapter complete; Portavoz evidence not accepted |
| Multiple per role with recommender | — | Planned (D25/M12) |

## Engine dependency boundary

FluidAudio is pinned to the reviewed upstream release `0.18.7`
(`a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb`, D724), carrying the D642 fixes
(#1164 and #1165) plus `0.18.7` Cohere Transcribe 2.0 CoreML fixes (`v3`/`v4`
`x * x` export, KV-cache ping-pong, memory-leak fix, 10 ms word timestamps),
TDT seam-gap repairs (#1256), download path-traversal hardening (#1259), and
offline diarizer fixes (#1224, #1251, #1252, #1254).
The Swift 6.2 manifest enables
only Diarizer; ASR/VAD remain available, while unused TTS resources and NeMo
linkage are excluded. D516's explicit-review policy remains; D539 records the
historical 0.15.8 admission, not this release's qualification. Matched
public-clip `0.18.5` vs `0.18.7` evidence and the remaining real-recording and
AMI field gates live in GAPS ("Upstream FluidAudio 0.18.7 matched public
evidence and remaining field gates"). Resolving another
dependency cannot move this exact version pin. Production imports remain in the
seven transcription/diarization adapters (`ParakeetEngine`,
`CohereTranscribe2Engine`, `NemotronLatin1120Engine`, `PyannoteDiarizer`,
`PyannoteDiarizationRuntime`, `SileroSpeechRegionDetector`, and
`SileroVoiceActivityDetector`).
App composition consumes Portavoz contracts. Live Parakeet streaming keeps its
window settings, batch serialization, and deployment floors unchanged.
`CohereTranscribe2Engine` adds an opt-in Refine/Import quality engine (D724)
backed by `ModelCatalog.cohereTranscribe2` (17 verified `f16` runtime files,
`4.34 GB`, `Apache-2.0`, `minimumRAMGB: 16`) under the shared `.qualitySpeech`
residency slot (mutually exclusive with MLX under D167, deferred during live
capture, and released on idle) with its own `RefineTranscriptionOperationFingerprint`
provider (`fluidaudio/cohere-transcribe-2.0`). Whisper large-v3-turbo stays the
default quality engine (`ModelCatalog.recommended(for: .finalTranscription)`).
Cohere resamples native-rate files to 16 kHz through one streaming converter,
and words its aligner leaves untimed keep their text, timed between their timed
neighbours.
An empty job validates terminal lineage without publishing a channel-scoped
preview clear. Before any admitted PCM, native text is an unbound-source error,
not microphone evidence.
Preview cadence, first stable commit and completion are distinct measurements.
Historical preview/confirmation latency is not an insertion-latency guarantee
for the new irrevocable-prefix contract.
The published stable count never shrinks within a job (D569). A re-decoded
continuation piece, such as an apostrophe suffix, can re-attach the last word to
a stable one. When it does, the manager keeps the earlier stable count and the
next re-decode retires only tokens past that prefix. Jobs without a token
subscriber keep the upstream behavior.

## Model registry — ModelStoreKit

- `ModelCatalog` with 14 pinned descriptors: `parakeetTdtV3` (21 artifacts, 483 MB, int8 subset), research-only `nemotronLatin1120` (10 artifacts, ~588 MB, lean fused-decoder subset), `speakerDiarization` (10 artifacts, ~14 MB), `sileroVAD` (five artifacts, ~1 MB, MIT, non-serving; `recommended(for: .voiceActivity)` returns nil so it is only loaded explicitly), `whisperLargeV3Turbo` (24 artifacts, ~1.6 GB), `whisperLargeV3_626MB`, `whisperTokenizer` (3 files), the four embedded summary profiles `mlxQwen35` (default), `mlxQwen35NineB`, `mlxGemma4TwentySixB` and `mlxQwen35ThirtyFiveB`, the retired `mlxQwen3` (kept so Settings can remove its files and `--mlx-smoke qwen3` can still load it), and evaluation-only Qwen3.5 0.8B/2B MLX challengers. Each `ModelArtifact` = relative path + sha256 + size; `resolveBase` is pinned to an exact Hugging Face commit. The compact challengers are reachable only through exact `--mlx-smoke qwen35-0.8b` or `qwen35-2b` tokens and never through Settings, product routing, or `recommended(for:)`; promotion requires Portavoz quality/resource evidence rather than upstream claims (D433).
- `ModelStore` (actor): keeps this API over the `LocalModelStore` package (D631). Each artifact downloads into staging, verifies size + sha256, and the whole model publishes with one atomic rename. `verify()` re-hashes; `ensureAvailable()` places what the Mac already has and downloads the rest. `ModelStore.userLibrary(consumer:)` is `~/Library/Application Support/com.johnny4young.local-models`; `ModelStore(rootDirectory:consumer:legacyRoot:)` is an explicit folder, as `--models-dir` uses. There is no default location or consumer. A model this consumer has not claimed reads as missing; asking for it downloads nothing when another app installed it. `Portavoz/Models` is a read-only seed; a seed that fails adoption is remembered by its newest modification date and hashed again only when that changes or the model is removed. `remove` returns `.removed`, `.keptForOthers(names)` or `.deferred`. At launch, `collectUnused(keeping: ModelCatalog.all)` retires claims an update re-pinned, which keep protecting their model for 14 days. `installedModels()` lists everything in the store for the data pane, and `changes()` tells the app when another process changes it, which drops the cached evidence in `VerifiedModelLifecycle`. `verifiedInstallation` reads no bytes for files hashed earlier in this process and unchanged since; `forceHash` reads them again.
- A full disk or quota (Cocoa out-of-space or POSIX `ENOSPC`/`EDQUOT`, including nested or multiple underlying errors) becomes `ModelStoreError.outOfSpace(path:)`, whether URLSession could not write its temporary download or staging, copying or publishing the verified file failed, so presentation can offer disk-space recovery. Other local write errors pass through unchanged. Other transfer failures retain `ModelStoreError.downloadFailed(path:underlying:)`; a failed transfer leaves any previous destination artifact intact.
- `VerifiedModelLifecycle` (actor): coalesces complete descriptor checks, returns an opaque `VerifiedInstallation` only after every pinned digest passes, and caches only successful evidence by descriptor ID + revision. Missing/corrupt results are never cached. Same-descriptor install/remove operations execute in invocation order; invalidation and forced verification supersede stale checks, and waiting callers retry current evidence rather than returning an obsolete result. Cancellation is honored before publication but not reported as false failure after a verified install commits. No app readiness path infers installation from one filename or aggregate size.
- **Exact local loading**: `ParakeetEngine` uses `AsrModels.loadLocal` on the verified directory with an explicit version, so the folder name does not matter, never the vendor download-capable loader. Missing files fail locally; an unexpected optional `CtcHead.mlmodelc` is rejected before compilation because it is outside the curated graph. `@concurrent` keeps synchronous CoreML loading off the caller's actor. ModelStore remains the only download authority.
- **Resident Parakeet files**: `ModelStore.lease` requires this consumer's claim, acquires the shared store's deletion lock before verification, and never downloads. App and CLI Parakeet v3 loading pass that opaque lease to `load(fromLeasedInstallation:)`; the engine, observer copies and live/batch jobs retain it until native cleanup finishes. A failed live job cancels output, joins its native recognizer through `finish()` and only then cleans up: the pinned vendor's `cancel()` does not itself wait for a suspended prediction. Cancellation or a failed load drops its reference after that boundary. A same-consumer removal or an all-consumer removal therefore defers while speech weights remain in use. On filesystems without shared file locks, the underlying store explicitly reports `isProtected == false` and retains its claims fallback. The raw-directory loader is for externally owned files, not shared-store product composition.
- The sha256 values come from the HF tree API (`/api/models/<repo>/tree/<rev>?recursive=true`): LFS provides `lfs.oid`; small files are hashed manually. Procedure in the doc comment for `ModelCatalog.parakeetTdtV3`.

### Optional Silero voice-activity capability (D548)

`SileroVoiceActivityDetector` is a session-scoped actor over one `AudioChannel`.
It calls only `ModelStore.verifiedInstallation` before Core ML's asynchronous
loader, then supplies the preloaded model to FluidAudio's `VadManager`;
neither the detector nor its loader downloads on failure. Inference runs on
CPU by default to avoid taking the live ASR accelerator slot. Its input is
mono `AudioChunk` PCM, converted by Core's phase-carrying streaming resampler
to 16 kHz and assembled into exact 4,096-sample frames. Missing or reordered
PCM and native rate changes reset model state and report a discontinuity, never
manufactured silence. A failed or cancelled inference commits no partial
model/resampler state; a concurrent producer is rejected rather than interleaved.

No app path serves the streaming adapter since dictation left Portavoz. Batch Whisper uses the separate
whole-file `SileroSpeechRegionDetector` (D603), which Refine and audio import
install with the same on-demand consent as Whisper itself. Neither ends
capture, alters a CAF, runs in the background, or claims improved meeting
talk-time. Activation, explicit model preparation,
resource admission, bilingual quality/latency evidence and the opt-in silence
countdown belong to the later serving slice (GAPS T37). An opt-in local test
reaches the actual Core ML/FluidAudio call site over pinned model bytes,
digital silence and a public English speech fixture; ordinary deterministic
tests cover chunk loss, rate transitions, cancellation-safe failure and
concurrency without treating that one fixture as universal accuracy evidence.

## Live: ParakeetEngine + mapper

- Custom sliding window **left 11 s / chunk 1.0 s / right 0.4 s** (≤ 15 s model limit). FluidAudio's `.streaming` preset does NOT work: its `hypothesisChunkSeconds` is dead code (it emits only on `chunkSeconds` = 11 s → 13+ s latency).
- The live manager's `SlidingWindowAsrConfig.language` is always unset: a fixed
  meeting language only labels live-caption segments, so a meeting fixed to a
  non-Latin language never drops English words from its captions. Batch
  recognition still passes a supported `TranscriptionHints.language`.
- Engine-internal preparation closures construct a fresh live/batch manager and
  load the already verified immutable weights. Preparation cleans up on failure;
  the returned manager transfers cleanup ownership to that transcription job.
  This boundary permits model-free tests through the real engine entry points;
  those tests verify requested configuration and error routing, not ASR quality.
- **Per-job token ownership** (`ParakeetSegmentMapper.RevisionStream`): the
  native strict stream exposes raw token IDs/pieces/timings with explicit
  retained/stable prefix counts, contiguous ordinal, job identity and absolute
  window/center sample regions. The producer derives stability from the existing
  decoder's trailing-word retirement boundary, not confidence or time overlap.
  `ParakeetTokenRevisionReducer` validates before mutation, emits stable tokens
  once and replaces its pending suffix. Origin zero, adjacent/equal-time tokens,
  subwords and legitimate repetitions do not require deduplication guesses.
  Missing terminal, invalid lineage or a producer failure cannot finalize the
  pending tail. The old frontier reducer is characterization-only, not serving.
- Stable deltas carry ephemeral word-boundary/continuation markers;
  `CaptionCoalescer` bypasses textual overlap trimming for those deltas. A
  continuation always extends its channel's open row (neither the 280-character
  cap nor a pause splits a word), the paragraph projector never splits one, and
  committed punctuation runs are kept regardless of length.
  `tokenPreview` replaces the mutable suffix in both consumers and is excluded
  from canonical captions/storage. Empty preview clears are meaningful, preview
  identity stays stable within a job, and the leading joining boundary is kept
  without suffix matching. Apple ranges and unmarked producers keep their policy.
- The native subscription is single-use. A reset, late subscriber or a closed
  job cannot resume strict lineage across old suspended inference. Successful
  finish publishes one terminal event even for empty input/empty final windows;
  cancellation or conversion/model/publication failure throws instead. Non-cancel
  failure clears preview and surfaces before a still-running feed completes.
- `ParakeetEngine` disables SDK console mirroring and suppresses below-warning
  diagnostics before preparing managers. Native display-confidence counters stay
  separate from immutable-prefix authority; terminal metadata does not count as
  another backend inference. This is not a waiver of Release-only model gates.
- Meeting microphone admission accepts high-confidence owned token fragments
  (single letters, numbers, punctuation) instead of applying whole-word shape
  rejection to each subword. The noise filter applies only to a committed delta
  that would open a new row: a delta extending the open row, or any
  continuation, is part of admitted speech and is never discarded by confidence.
  The coalescer's empty/character-noise/punctuation-row checks remain. Unmarked
  phrase results retain the existing noise policy; token ownership is not proof
  of speech.
- A segment made only of short English or Spanish replies (yes, OK, agreed,
  mhm, not yet, and their Spanish equivalents) survives the confidence and
  no-vowel rules down to a 0.15 floor of its own, because such replies can
  score below the 0.42 floor. Below 0.15 they are treated as replies
  hallucinated on silence, as live captions run no echo filter afterwards.
  Thanks-phrases are excluded: models hallucinate them on silence.
- A native live job binds its first audio channel and rejects a later channel
  change before feeding that PCM. Non-finite samples become silence with the
  sample count preserved, so a device glitch neither ends the session nor shifts
  producer positions; an invalid sample rate still fails the job. Each invocation has fresh decoder/reducer
  state. Completion drains buffered updates; failed/cancelled jobs cancel and
  join their consumer before native cleanup. Output termination remains an
  asynchronous cancellation request, not an awaitable quiescence contract.
- Batch: long-form disk-backed `AsrManager`, `parallelChunkConcurrency: 1` (courtesy to the live slot), `melChunkContext: false` (recommended for multilingual v3). Sentence segments by punctuation (TDT timings contain no gaps: pause splitting almost never triggers; `sentenceTerminators` + 0.5 s pauseSplit + 15 s max). TDT often times a closing mark after a pause, so a punctuation-only piece joins the open sentence instead of starting a row, an opening mark (`¿`, `¡`, quotes, brackets) never ends one, and a row's span covers only its lexical pieces; a group with no letter or digit is dropped.
- `TranscriptionScheduler` (D7): immediate live lane; serial FIFO batch slot in
  `Task.detached(priority: .utility)`. Queued batch callers carry identified
  throwing continuations and are removed immediately on cancellation,
  including cancellation that races the actor enqueue; a cancelled caller is
  never retained behind an unrelated long transcription. Actor serialization
  installs each continuation before the nonisolated cancellation handler can
  mutate the queue; a second check after slot handoff releases the lane instead
  of admitting a cancelled caller to its job. In the macOS recording path, the
  private `StartRecordingRuntime` creates
  one bounded, non-suspending feed per selected channel before capture. A
  recording-scoped attacher owns one pinned Parakeet runtime lease, connects
  direct streams immediately when the verified engine is resident, or joins
  the process-owned load and connects them later; these streams never enter or
  wait for the serial batch slot. File imports, Refine, and durable first-pass
  recovery remain serial batch work.
- D148 measures the live execution lane separately from batch queue wait and
  execution. The app also measures verified Parakeet and Whisper
  prepare/load/release plus actual Refine, Import, durable-recovery, and live
  consumer work. Descriptors contain only workload class, resource family, and
  operation; no audio callback is instrumented, and the scheduler's capacity
  and FIFO behavior are unchanged.
- `TdtDecoderState()` is `throws` and is passed `inout` (local variable). `ASRResult.duration` = 0 on the disk-backed path → read actual duration with AVAudioFile.
- First load compiles for ANE (~14 s for the encoder on M4 Max); CoreML caches it afterward (~1 s).
- Licenses: Parakeet v3 model CC-BY-4.0, FluidAudio Apache-2.0, WhisperKit MIT — all MIT-compatible with attribution.
- `ParakeetEngine` loads only the v3 graph. The catalog no longer pins 1.x's dictation-only Parakeet Ultra, so the launch-time `collectUnused(keeping: ModelCatalog.all)` retires Portavoz's claim on its files; a retired claim still protects them for 14 days, and after that the shared store keeps them only while another app, such as Secreteo, claims or leases them.

### Opt-in public live-work observations (D484)

`ParakeetEngine.observingLiveWork` shares the already verified immutable model
weights in a separate engine wrapper; it does not load models or change batch
routing. With no observer, no probe is allocated. One fixed-size lock-protected
probe counts accepted chunks/frames, rejected PCM conversions, successful public
update payloads, token/timing array lengths, confirmation flags, and updates
consumed after `finish()` begins. Cumulative payload lengths are not unique token
counts, and updates consumed during drain may have been emitted earlier.

Monotonic phase durations distinguish model-manager preparation, audio feed,
backend finish, update-consumer drain and cleanup. Input changes, negative or
overflowing counts, backward phases/clocks and incomplete successful lifecycle
mark the observation invalid. The terminal value seals once; late updates cannot
mutate it. Cancellation is reported as cancellation even if stream iteration
ends without throwing. No audio, text, token IDs or timing arrays are retained.

The pinned backend does not expose its internal prediction attempts, failed
windows or queue depth; the sidecar explicitly says those counts are unavailable.
Failed manager preparation includes its owned cleanup in the load phase; no
prepared manager transfers to the job in that case. Once preparation succeeds,
the existing stream cleanup/drain behavior is unchanged. This instrumentation
does not demonstrate backend backpressure or cancellation drain correctness.

## Research-only live challenger: Nemotron Latin 1120 ms (D355)

- `ModelCatalog.nemotronLatin1120` pins the exact upstream revision and all ten
  files required by FluidAudio's lean B1 path. Native Swift computes mel input;
  the fused `decoder_joint.mlmodelc` makes bare decoder/joint and preprocessor
  bundles unnecessary. Before load, an exact directory fence rejects every
  symlink, special file, unlisted file, and unlisted directory: FluidAudio's
  optional-bundle discovery must never choose an artifact outside the verified
  descriptor. The registry entry is not returned by `recommended`.
- `NemotronLatin1120Engine` preloads one immutable
  `SharedNemotronMultilingualModels` set, then constructs a fresh actor-owned
  stream manager for every transcription. Per-stream caches, decoder state,
  audio conversion, prediction buffers, cancellation, finalization, and cleanup
  therefore never cross jobs.
- The upstream manager exposes cumulative stable token timings. The adapter
  remembers an integer token cursor and emits only its new suffix; timestamp
  filtering is forbidden because adjacent RNN-T tokens may share a timestamp.
  Cursor regression, non-finite timings, invalid PCM, missing/unsupported
  language, and vocabulary prompts fail closed. A timing-free final transcript
  has one duration-bounded fallback segment.
- The only composition path is
  `portavoz-cli bench-live --engine nemotron-latin-1120 --language en|es`.
  It validates hints before a possible ~588 MB download and reuses the existing
  real-time pacing, finalization-lag, WER/CER, and JSON evidence harness. That
  harness now rejects nonpositive duration and invalid audio, propagates stream
  and file-read failures instead of returning partial evidence, and cancels and
  drains its real-time feeder if an engine fails or ends early. The app,
  recording, scheduler, residency ledger, and product model UI do not reference
  this candidate.
- OpenMDW-1.1 is recorded as upstream license metadata, not accepted
  redistribution policy. Parakeet remains the live engine until the same
  owner-reviewed bilingual corpus demonstrates quality, names/digits,
  code-switching, latency, thermals, and resident memory on supported Sequoia
  and Tahoe hosts and the owner accepts the license/attribution obligations.

Live transcript presentation also receives a content-free quality signal when
the accepted system channel remains at the PCM ceiling. This warning is
derived from the durable writer's compact level evidence, uses captured
duration rather than callback count, and never changes Parakeet input,
captions, or stored audio. It tells the user that the source may already be
distorted; Refine remains the explicit quality pass and field WER/CER remains
the acceptance measure.

Standalone terminal transcription enters
`ApplicationKit.TranscribeAudioFile`. The use case admits a readable file,
constructs language/vocabulary hints, owns stable progress and result metrics,
and delegates the selected Parakeet or Whisper engine to an executable adapter.
Commands never construct `ModelStore`, `ParakeetEngine`, or `WhisperEngine`.
Synchronous verified-download callbacks are relayed in order and drained before
the result is printed, so a late percentage cannot appear after terminal
success (D103).

### Audio-first model readiness and recovery (D70)

Recording does not await `ModelStore` downloads or Core ML compilation. The
app runtime claims a lease only when Parakeet is already resident, creates
bounded `bufferingNewest` feeds, and starts durable mic/system capture. A
resident model attaches immediately; otherwise `LiveTranscriptionAttacher`
joins the shared verified Parakeet task and connects the same active recording
when it completes. The attacher retains that exact engine/use token until every
live stream drains. Stop cancels only its waiter and returns immediately; if the
process load later completes, the inactive attacher ends the new lease without
publishing captions.
Recording acquires a type-erased live-engine handle from
AppServices; its completion retains and ends the underlying Parakeet use token.
The resident-only acquisition remains synchronous and cannot trigger a model
load. This changes the borrower boundary, not the default engine or batch
recovery model.
Only recent context and future frames enter the late live consumers, so a long
download cannot accumulate an unbounded inference backlog. Typed preparing,
available, and failed state keeps the recording UI honest.

If no live transcriber existed at Start, even if it attaches later, or either
direct stream throws, the session carries a recovery bit into `StopRecording`
because the finalized audio before attachment still needs complete coverage. Stop admits an exact
`.transcription` job whose length-framed fingerprint binds meeting ID, source
transcript revision, Parakeet provider/model/revision, automatic multilingual
mode, no vocabulary, and the current finalized channel IDs, health, checksums,
durations, and byte counts. Pending evidence, missing-only evidence, and purely
silent audio cannot produce runnable work.

`ApplicationKit.ProcessPostCaptureJobs` revalidates that fingerprint and asks
the app capability adapter to join only verified Parakeet loading and transcribe
healthy/clipped system and microphone files through the serial batch scheduler
while preserving their real `AudioChannel`. Automatic mode
uses no fixed language and no vocabulary so a mixed Spanish/English meeting is
not biased or translated. Mic fragments pass `TranscriptNoiseFilter`,
`SpeakerEchoFilter` and `MicBleedFilter` (see "Speaker echo" below); StorageKit then atomically publishes the complete attributed
cast/transcript, advances `transcriptRevision`, completes the owned lease, and
enqueues exact diarization. The application workflow owns job leases,
dependency admission, retry/cancellation, and publication order; the adapter
owns recording paths, filesystem validation, engines, and preferences. Whisper
Refine remains the explicit reviewable quality pass and is not replaced by this
safety net.

## Quality: WhisperEngine — `Sources/TranscriptionKit/WhisperEngine.swift`

Two whisper.cpp-era hardening patterns are deliberately absent, verified against WhisperKit's source (Jul 2026): per-job decoder-state isolation is structural — WhisperKit prepares fresh decoder inputs and KV cache on every transcription call and Portavoz builds promptTokens per call, so the prompt_past cross-job poisoning class cannot occur; and VAD speech-only stitching stays out because refine requires exact timestamps, which stitching desynchronizes (the pattern's own reference implementation skips it whenever timestamps are requested). Speech-gated decoding (D603, item 6) is different: each speech window is decoded on its own and its segments are shifted by the window's start, so timestamps stay exact. The other input-side protections are peak normalization, digitally-silent channel skipping, single-worker decoding, and anti-boilerplate hygiene.

Model load degrades before it fails (Jul 2026): a failed load — accelerator context creation is the recurring field class (ANE/GPU contention, stale Metal contexts) — retries exactly once with CPU-only compute units via the pure, tested `AcceleratorFallback`; a user cancel never triggers the second load, and a dual failure surfaces both causes so diagnostics distinguish an accelerator-only fault from a broken model directory. Artifact downloads were already atomic before this (D113: verified sibling staging + streaming sha256 + atomic rename preserving the previous file).

Hardened against 3 REAL WhisperKit failures (all reproduced and verified, Jul 2026):

1. **`concurrentWorkerCount: 1`** — the default is 16, and workers race over shared decoder state: entire chunks disappear SILENTLY and nondeterministically (a real 482 s meeting collapsed to 3 segments; WhisperKit's VAD-chunked path only logs a failed chunk; since 1.2.0 it throws when every chunk fails). With 1 worker: correct and 23x (the ANE serializes anyway).
2. **Peak-normalize before transcription** (`AudioLevel.normalizePeak`, target 0.9, gain cap 20x): WhisperKit's EnergyVAD gates on ABSOLUTE energy (0.02 threshold), and a low-volume meeting falls below it → "no hay voz."
3. **Coverage retry based on CLEAN segments**: if the chunked decode throws (every chunk failed) or transcribed speech < 20% of file duration (audible audio > 60 s), decode again sequentially (`chunkingStrategy: nil` — that path DOES propagate errors) and WITHOUT promptTokens. Two covered traps: poisoned chunks return valid timespans with text that `cleanSegmentText` empties (raw coverage is misleading), and the vocabulary prompt derails windows that do not mention the terms (verified: with 12 terms, only the chunk that said them survived). Verified: 3 → 82 segments with vocabulary. A chunked failure on shorter or silent audio, or one whose sequential retry finds nothing either, propagates instead of returning an empty transcript, and a cancel propagates without the second decode even when the chunker returned partial results.
4. **Anti-silence hygiene**: segments without lexical content (for example, `.` alone) do not enter the final result; in addition, if the mic channel produces the same short Whisper boilerplate on a VAD cadence (real case: `Me: Thank you.` every ~30 s without the user speaking), post-processing removes it. An isolated occurrence of "Thank you" is preserved. `WhisperEngine.decodingOptions` turns off WhisperKit 1.2.0's no-speech checks and its 1 s limit on a window's first timestamp, and keeps the first-token threshold at -1.5 on every attempt (WhisperKit ignores it on the last one, which would return random high-temperature text), so the library defaults neither erase a quiet reply nor move a phrase that follows silence. `WindowScoringTextDecoder` averages log probabilities over the whole window, prompt and end-of-text tokens included, because the temperature fallback (-1.0) and `TranscriptNoiseFilter`'s floors depend on that scale. WhisperKit 1.2.0 also decodes windows of 1 s or less, which 1.1.1 skipped: those keep only text decoded at temperature 0 that is either a known short reply (`TranscriptNoiseFilter.isShortReply`) or averages at least -0.5 over its sampled tokens, because counting the prompt lets a click pass as "you." at 0.64. Measured with large-v3-turbo on windows of at most 1 s whose text came from the first decode (Jan 2027): the rule drops 47 of 72 non-speech results (synthetic bursts, system sounds, real pauses), keeps all 73 correctly decoded synthetic replies and 94 of 96 correctly decoded words cut from real recordings; the average alone would lose 21 of the 73 replies.
5. **Spoken language preserved per segment (D35/D130)**:
   `TranscriptLanguagePolicy.automatic` always leaves the full-channel
   `hints.language` nil, even when stale meeting metadata or provisional
   segments appear homogeneous. `WhisperEngine` also sets WhisperKit
   `detectLanguage = true` in that mode: nil alone is insufficient because
   WhisperKit otherwise disables detection while decoder prefill is enabled
   and falls back to English. Each VAD result retains its detected language,
   while `task = .transcribe` preserves spoken-language output instead of
   requesting translation. A fixed transcript policy is an explicit
   per-meeting recovery tool for weak/noisy audio; summary and UI language
   never become recognition fallbacks. Refine recomputes `Meeting.language`
   from the attributed result and clears stale aggregate metadata when the
   result is mixed or unknown.

6. **Speech-gated windows & discontinuity safety (D603, D725, D727)**: when the caller passes a
   `SpeechRegionDetecting` (Refine, audio import and the CLI pass
   `SileroSpeechRegionDetector`), the peak-normalized channel is segmented by
   Silero (threshold 0.5, minimum speech 0.25 s, minimum silence 0.5 s,
   regions at most 28 s). `SpeechDecodeWindows.plan` pads regions by 0.2 s,
   clamps padding at recorded capture discontinuities of at least
   `CaptureDiscontinuity.significantGapSeconds` (`0.5 s`), refuses to merge
   neighbours across such discontinuities even when the gap is under 2 s, and
   packs remaining neighbours separated by at most 2 s into windows of at most 28 s.
   `ParakeetSegmentMapper` attaches transient `TimedWord` arrays (`words`,
   excluded from `Codable` and SQLite) for Parakeet batch and Cohere 2.0,
   marking only Cohere's synthesized untimed-window entries as `isInterpolated`.
   `TranscriptDiscontinuitySplitter` (PortavozCore) trims edge discontinuities
   of any length and splits across interior discontinuities `>= 0.5 s` in
   `StopRecording` (preserving caption IDs referenced by live Companion
   provenance), `ProcessPostCaptureJobs`, and `RefineMeeting` **before**
   per-channel `VocabularyNormalizer` runs (a rewrite clears that segment's `words`). Segments with real `words` split via
   `TimedWordIntervalAlignment` (`0.25 s` edge tolerance, monotonic clamp,
   discarding real-timed words deeper inside digital silence); segments whose
   `TranscriptSegment.wordAlignment` is unavailable (no `words`, interpolated or
   non-finite timings, an empty or whitespace-only word, or joined words that
   do not match the text, D728) fall back to proportional allocation
   (`NLTokenizer(unit: .word)` with grapheme fallback for unspaced scripts such
   as Japanese/Chinese). `TranscriptDiscontinuitySplitter.splitWithMetrics`
   exposes content-free `hadDiscontinuities`, exact real-timed
   `droppedWordCount`, and `droppedSegmentCount` counts: `RefineMeeting`
   records `droppedGapWords` and `droppedGapSegments` in
   `GenerationRun.metricsJSON` whenever a processed channel had discontinuities
   (omitting both keys when clean), and `StopRecording`, `ProcessPostCaptureJobs`,
   and `RefineMeeting` report counts through the content-free
   `TranscriptProcessingDiagnostics` port (inert by default; backed by
   `os.Logger` in the app). Diarization `SpeakerTurn` splitting continues to
   subtract every recorded `.system` gap.
7. **Opt-in Whisper word timestamps (D728)**: `WhisperEngine.transcribeFile`
   accepts `wordTimestamps: Bool = WhisperEngine.defaultWordTimestamps`
   (default `false`), maps `segment.words: [WordTiming]?` onto
   `cleanedSegmentText` via `WhisperEngine.mapWordTimings` (whitespace-free
   Unicode scalar stream alignment with exact UTF-8 byte verification), and
   shifts `words` alongside `startTime`/`endTime` in
   `TranscriptSegment.shifted(by:)` while preserving `rawText` and
   `liveUpdateMode`. Although the mapper reached 100% alignment eligibility
   (267/267 segments on AMI `IS1009a` with `whisper-large-v3-turbo`), paired
   Apple Silicon runs showed WhisperKit's `wordTimestamps: true` mutates
   decoder `seek` (`TranscribeTask.swift:221-223`), diverging text and dropping
   spoken sentences (`exactTextMatch = false`, `1,429` word diffs on 14 min
   VAD; `+34.4%` overhead on 180 s VAD, `+2.6%` on 14 min VAD). Default stays
   `false` until upstream WhisperKit decouples word timestamps from `seek`
   (see `docs/GAPS.md`). On the live lane, `BoundedLiveAudioFeeds` sizes `.system` to
   `1_024` packets (~10.9 s at 512-frame IOProc callbacks) and `.microphone` to
   `128` packets (~10.9 s at 4096-frame callbacks), inspects `yield` `.dropped`
   evictions to distinguish `isPadding` bursts from real-audio loss (triggering
   `requiresRecovery` only on real-audio drops; the engine pulls straight from
   the bounded feed, so a slow engine's backlog stays where eviction applies), and `LiveTimelineRemapper` maps
   cumulative engine fed-time back to CAF file time with `0.5 / sampleRate`
   sub-sample tolerance and left-continuous end boundaries.
   Silence between windows never reaches the decoder. In automatic mode each
   window's language comes from WhisperKit's temperature-0 detection, limited
   to English and Spanish: a window detected as anything else takes the
   channel's majority supported language; when no window was detected as a
   supported one, Portuguese, Galician, Catalan, Italian and Occitan map to
   Spanish and anything else to English (D606). Only a window whose detection
   failed and has no majority stays automatic. The window then decodes
   sequentially with that language fixed, so temperature fallbacks cannot
   resample it. A fixed policy language applies to every window. Segments
   are shifted back to file time and pass the same hygiene as before.
   `FaintSpeechFilter` (both paths) then drops a row that lasts at least 3 s,
   holds under 0.5 words per second and whose 90th-percentile level over
   0.1 s frames stays within 10 dB of the channel's noise floor (the 10th
   percentile of those frames); the dropped seconds are subtracted from the
   detected speech. A
   missing model or a detection failure keeps the whole-file path above,
   including its coverage retry. `FileTranscription.detectedSpeechSeconds`
   carries the detected speech, and the Refine review warns that a draft
   "probably failed" when Whisper decoded under half of it
   (`SpeechDecodeEvidence`, measured before echo and boilerplate filters).
   Only ungated drafts compare against the current transcript, which may be
   mostly silence hallucinations; the field meeting decoded 905 s of 953 s
   detected while its old transcript claimed 263 minutes. On the 169-minute field meeting's first 20
   minutes this removed 38 "Thank you." rows from the system channel, every
   Japanese and Russian mic row, the German rendering of an English passage
   and the invented speaker labels, and cut decoding time by about a quarter.
7. **Caption markers**: subtitle-style speaker labels ("JOHN MUELLER: …",
   one to three upper-case words with a colon) and leading dialogue dashes are
   stripped from Whisper segment text. "Gracias", "gracias por ver" and
   "gracias por ver el video" join the known microphone silence boilerplate.

- Loads model+tokenizer from verified, leased directories (`ModelStore.ModelLease`), `download: false` (never downloads without verification). Local tokenizer avoids the network and stays deletion-locked while prepared or resident.
- Speech-gated `transcribeSpeech` slices each speech window lazily per iteration instead of materializing all window copies simultaneously (avoiding a 2× PCM memory spike on multi-hour recordings), and `transcribeWholeFile` skips the sequential retry when normalized audio has no audible signal (`peak < 0.01`).
- Vocabulary (`hints.vocabulary`) → `promptTokens` as a natural sentence in the homogeneous spoken language ("In this meeting we discussed …" / "En esta reunión hablamos de …", not a "Glossary:" list); for mixed/unknown meetings, the prompt is omitted to avoid biasing Whisper toward one language. WhisperKit prepends it with `<|startofprev|>` and filters special tokens.
- `timings.inputAudioSeconds` under-reports with VAD → duration comes from the file.

### Proactive verified preparation (D71)

`WhisperEngine.prepare` downloads, verifies, and acquires `ModelStore.ModelLease` locks for both the selected Turbo/Compact descriptor and the shared tokenizer through `ModelStore`, reporting one byte progress domain across both stores. It returns an opaque `PreparedModel` retaining those leases whose directories cannot be constructed outside TranscriptionKit. `loadPrepared` is the only runtime-allocation path after that split, transfers the leases onto the resident `WhisperEngine`, and still sets `download: false`.

The macOS composition root serializes one preparation task across Settings,
Refine, and external-audio Import. Settings can start it explicitly, and its
lifetime is independent from the Settings window. Matching consumers join the
active task; a different variant waits rather than starting a second large
transfer. Successful verification leaves the opaque token app-scoped so the
first later quality pass does not hash the full model again, while the loaded
Whisper runtime still releases after two idle minutes. Deleting that variant
invalidates its token and runtime. Persisted readiness is conservative: every
pinned model and tokenizer artifact must pass its expected SHA-256 digest;
actual preparation always re-enters `ModelStore` verification/repair before a
new token can be produced. Settings inventory, support diagnostics, and MLX
provider resolution use the shared verified lifecycle rather than separate
filesystem probes. The production root is
`~/Library/Application Support/com.johnny4young.local-models`, not the application
bundle, so `make install`, Sparkle replacement, and Homebrew application-bundle
upgrades preserve verified models. Preparation now carries an explicit activity bit:
Settings, Refine, Import, and CLI say **checking local files** during a
checksum-only pass and show **downloading** with a percentage only after
ModelStore found missing or corrupt pinned artifacts. Integrity verification
remains mandatory in both paths.

### Role-specific speech readiness (D73)

Parakeet, pyannote, and Whisper are independent app-scoped capabilities, not a
single readiness bundle. Separate retained tasks deduplicate each verified
load across concurrent callers. Parakeet acquisition also returns one
active-use lease per recording, durable first-pass file,
onboarding check, or measured benchmark operation. Durable first-pass recovery
asks only for Parakeet. Refine prepares only required Whisper before its composite
transcription attempt and requests only pyannote when best-effort speaker
attribution begins. External-audio Import also requests pyannote directly and
never loads Parakeet as an incidental dependency. Explicit onboarding/model
setup and the recording benchmark remain the only paths that intentionally
request both live models.

This keeps optional attribution failure from blocking transcript recovery and
prevents an unrelated live-model compile/download from failing a Whisper
quality pass. A pyannote failure during Refine still follows the application
contract below: the draft succeeds with honest unattributed system segments.

### External audio import (D46)

`ApplicationKit.ImportMeeting` owns the external-file workflow without
constructing model objects itself. Shared Whisper preparation and recognition
are required; pyannote is acquired once, only after recognition succeeds (D532).
Both optional preparation and attribution failure retain the recognized words
without invented speakers. An unavailable preparation never invokes the
unprepared diarizer. Cancellation in either phase still rejects publication and
joins release; it is not converted into successful degradation. This replaces
the former required-first/optional-second acquisition contract. The use case
transcribes the copied system-channel file with the once-sampled
`TranscriptLanguagePolicy` and vocabulary. Automatic mode leaves the hint nil,
so a mixed Spanish/English recording keeps each segment's detected language;
the independently configured summary language never becomes a recognition
fallback. A required transcription failure rolls back the staged copy before
the aggregate exists. Once Whisper was prepared, the same idle release policy
as the released import path is scheduled on every later exit.

The durable-import worker reuses this same pipeline through owned-file/store
adapters; it does not run an additional live engine. The summary job
enqueued with the transcript is fingerprinted for the accepted revision one, so
a newer transcript or correction supersedes it like any post-capture summary. Native copy tests do not evaluate
Whisper recognition or pyannote quality.

### Meeting refinement (D47)

`ApplicationKit.RefineMeeting` owns the quality re-pass without constructing
model objects or reading platform settings/files itself. The app adapter
resolves retained system/microphone channels off the MainActor, samples the
global transcript policy and vocabulary once, and maps typed progress while the
use case prepares required Whisper, transcribes, requests pyannote only for
best-effort attribution, and builds the
reviewable `RefineDraft`. A per-meeting fixed Spanish/English recovery choice
overrides the sampled policy; automatic mode always leaves the complete-channel
Whisper hint `nil`, and the aggregate language is recomputed only when the
result is homogeneous. Summary/UI language and stale meeting metadata never
enter recognition.

Digitally silent channels never reach Whisper — but only a channel proven
silent. `AudioSilence.fileIsSilent` reads the file in ~1 s blocks and can
conclude silence *only* by reaching the end intact; a read that fails short of
it returns false, exactly as an unopenable file does (D299). Not a capture
file: `CaptureFileWriter` uses CAF precisely so a killed recording stays fully
readable. The reachable inputs arrive from elsewhere —
`resolveExternalRefineAudio` passes arbitrary user-imported files, and
`MeetingAudioLayout` resolves compressed `.m4a` copies and legacy WAV — plus any
read that fails because the recordings volume went away mid-scan.
`TranscriptContentPolicy`
removes rows with no letter or digit from both system and microphone results;
Whisper mapping, Parakeet batch mapping, the post-capture and Refine boundaries
in ApplicationKit, accepted-aggregate storage, and intelligence formatting
independently enforce the same minimum. Transcripts stored before the
post-capture boundary existed can still hold such rows; the accepted and
composed readings hide them unless a correction targets one. Microphone
results then pass through `TranscriptNoiseFilter`, `SpeakerEchoFilter` and
`MicBleedFilter`, preserving the released anti-hallucination and echo behavior.
Where the transcript decides what to keep (live captions, post-capture and
Refine), `TranscriptNoiseFilter` also keeps numeric replies with Unicode decimal
digits: one digit from 0.6 confidence, more from `confidenceFloor` (0.42), or
two or more with no confidence. Sound marks, asterisks, unmatched brackets and
digit loops are excluded. Chapters, question gates and echo coverage keep the
strict answer. `MicBleedFilter` drops a figure-only microphone row that an
overlapping system row says, and Whisper's repeated-silence check also counts
bare figures.

**Speaker echo (D602).** When both channels carry audio, post-capture
transcription and Refine ask the app adapter for a `MicrophoneEchoProfile`.
`MicrophoneEchoAnalysis` streams both files at 16 kHz in three passes with
bounded memory (about 4 s and 26 MB for a 169-minute meeting):
1. Per-frame envelopes estimate the speaker-to-microphone delay (0-640 ms) and
   the microphone noise floor per band. An envelope correlation below 0.5, or
   under ~10 s of remote audio, means no measurable echo (headphones, muted
   speakers) and returns nil.
2. Twenty log-spaced bands (150 Hz-7 kHz) learn a per-band echo gain as the
   0.8 quantile of microphone/system ratios while the system side is loud.
3. Each 16 ms frame records microphone energy and the near-end energy that
   exceeds 4x the predicted echo (max over a -16 to +96 ms tail) plus twice
   the noise floor.

The model is magnitude-only because laptop speaker processing is
level-dependent; a linear canceller reached only ~4 dB on field audio.
`SpeakerEchoFilter` treats a microphone row as echo when at least 90% of its
energy is predicted echo (10 dB), for every row length. Only real remote speech
counts against it: system rows that are only sound tags (`[Music]`,
`(applause)`, `♪`) or that `TranscriptNoiseFilter.isLikelyNoise` rejects are
ignored. An echoed microphone sound tag is dropped. An echo row is dropped when
that speech covers at least half of it; a rejected row, which the transcript
still shows, also covers an echo that `MicBleedFilter` finds repeats it. A row
that sound tags overlap and no remote speech overlaps stays with the user.
Otherwise it moves
to the system channel, with the same identity, timed words and live update
mode so diarization attributes it to the remote speaker, only when it
overlaps remote speech or fills a gap with remote speech on both sides, every
step of that chain under 1 s (`recoveryWindowSeconds`). A passage the system
transcript missed between two remote rows therefore moves whole. A chain that
touches remote speech on one side only, such as a reply right after a
question or a passage at the start or end of a remote turn, stays with the
user. A row must lie
entirely within the measured interval, from zero through the end of the last
analysis window; the exact end is included. Each 512-sample window advances 256
samples, so that end lies one hop past the frame count times the frame
duration. Analysis stops at the shorter channel's last complete window, so a
row crossing that measured end receives no attenuation estimate and retains its
microphone identity, channel and text.
Rows outside the measurement, and every row when the profile is nil or
unavailable, stay with the user. `MicBleedFilter` preserves its `>= 5` word
containment rule and exact/edge rules while requiring a compact ordered span
(exact LCS) plus bigram inside pause-bounded system streams for 3–4 word
utterances so scattered common words never delete short user replies. A
known English contraction (`n't`, `'ll`, `'re`, `'ve`, `'d`, `'s`, `'m`;
"can't" -> "can", "won't" -> "will") compares as its stem, so "we'll" matches
"we" but never "well"; elisions and names ("c'est", "O'Brien") stay whole.
The analysis never writes audio; capture files remain raw. Required preparation/transcription errors
propagate; diarization degrades to honest unattributed segments; cancellation
is never swallowed. Every exit after model ownership begins schedules both
Whisper and recording-engine idle release. The draft carries the source
`transcriptRevision`; acceptance is a separate ApplicationKit use case and
StorageKit transaction that rejects stale drafts rather than overwriting a
newer transcript.

The terminal's `RefinePersistedMeeting` wrapper uses the same draft and apply
use cases. It loads the current `MeetingDetail` through an injected reader,
optionally resolves explicit audio through the file port, and applies only the
revision-fenced draft it just produced. External files are fingerprinted with
streaming SHA-256 rather than loading the whole recording into memory. The CLI
maps typed progress to its existing download, per-channel timing, and
diarization messages (D103).

Refine defines one exact composite operation identity across the non-silent
channels that actually reach Whisper. The length-framed SHA-256 fingerprint
binds meeting/source revision, the selected WhisperKit provider/model/revision,
automatic or fixed language hint, ordered vocabulary material, and each
channel's audio digest. Those components are appended in small, explicitly
typed steps so the supported Sequoia Swift 6.2 compiler retains the exact same
order and operation identity. Finalized v6 capture checksum evidence is reused
only after the current file size matches; legacy recordings are streamed
through local SHA-256. Raw paths and vocabulary never enter the persisted
envelope. A successful run stays in the review draft until Apply; discarding it
or losing the revision fence stores no success. Failure or cancellation after
the attempt begins stores only a content-free standalone terminal run best
effort (D65); that write is detached from the caller's cancellation, so a
cancelled run still persists.

## SpeechAnalyzer spike (M12/D25) — status and findings (Jul 2026)

`SpeechAnalyzerEngine` (macOS 26, `#if canImport(Speech)`): implemented against the local SDK's REAL `.swiftinterface` — same shape as Parakeet live for identical benchmarks. Spike findings:

1. **SpeechAnalyzer DOES accept custom vocabulary** — `AnalysisContext.contextualStrings[.general]` exists in SDK 26.5 and the engine wires it from `hints.vocabulary`. This CORRECTS round 2 research ("lost contextualStrings") — it arrived in a beta after the reviews.
2. **⚠️ Hangs in CLI processes without a bundle**: `SpeechTranscriber.supportedLocale(equivalentTo:)` (first await) suspends FOREVER in `portavoz-cli` — sample shows the cooperative pool empty and the run loop parked (the Speech daemon never responds to a process without bundle/TCC context). **The live-role benchmark must run INSIDE the app** — `NSSpeechRecognitionUsageDescription` has already been added to Info.plist.
3. **Shared harness**: `LiveTranscriptionBench` (TranscriptionKit) paces the file in real time (1 s chunks) and measures finalization lag. It bounds feeding by integer source frames, including the final partial chunk: independently rounded duration sums must not issue an extra `AVAudioFile.read` at exact EOF, which throws instead of yielding zero frames on supported WAV input. Entry points: `portavoz-cli bench-live --engine parakeet` and, for speech, `Portavoz.app/Contents/MacOS/portavoz-app --bench-live <file> [--seconds] [--language]` (hidden launch argument: runs in-bundle, prints to stdout, exits).
   The development CLI returns a failing process status for invalid input or benchmark failure; automation also requires the JSON receipt for a completed score.
4. **Accuracy lane (MODEL-001, Jul 2026)**: `TranscriptionAccuracy` (TranscriptionKit, pure, 5 tests) computes WER and CER with rolling-buffer Levenshtein over normalization that keeps Spanish accents — they are phonemic ("papa" vs "papá" is a real error), while case, punctuation, and whitespace are not. `bench-live --reference <txt> --output <json>` reports final-only WER/CER (`wer_source: final-only`). Short utterances may emit only volatile updates, so final-only WER can be 100% on them. The score does not certify user replacements or model quality without a representative corpus. Third-party accuracy tables are citations, never our measurements.
5. **Nemotron challenger (MODEL-001/D355, Aug 2026)**: FluidAudio
   introduced this capability before the current upstream 0.18.7 pin, which retains
   `StreamingNemotronMultilingualAsrManager` and tagged downloadable Nemotron
   3.5 ASR Streaming Multilingual 0.6B CoreML variants. The Latin-vocabulary
   ship serves English and Spanish, and the upstream benchmark documentation
   identifies 560/1120/2240 ms tiers targeting macOS 14+/iOS 17+. This
   supersedes the earlier Qwen3 wait: FluidAudio 0.15.3
   explicitly removed that experimental backend. No upstream WER/RTFx value is
   a Portavoz result. D355 now supplies the **non-serving, sha256-pinned 1120 ms
   Latin adapter** through `bench-live --reference/--output`; no model was
   downloaded and no quality run is implied by that code delivery. The next
   step is the same owner-reviewed bilingual comparison against Parakeet v3 for
   accents, code-switching, names, digits, latency, thermal, and resident
   memory. Product routing stays unchanged until that evidence wins within
   D7/D137 resource budgets and the OpenMDW-1.1 redistribution/attribution terms
   pass owner review.
6. **⚠️ Finalization bug (fixed)**: `finalizeAndFinishThroughEndOfInput()` is called by the FEEDER when the input is exhausted — sequencing it after the `transcriber.results` loop deadlocks (results ends only when someone finalizes; the first benchmark remained parked forever).
7. **AVAudioConverter concurrency boundary**: the converter's `@Sendable` input callback receives its fully initialized, immutable source through one private lock-protected one-shot box. The localized `@unchecked Sendable` proof avoids mutable captures and does not suppress AVFoundation concurrency checking at import scope (D118).
8. **Structured cancellation and input ownership**: the input feeder is a child task of the results scope, not an unstructured task. Results completion, error, or consumer cancellation cancels and drains the feeder before output termination; its input continuation always finishes, and one actor gate invokes `cancelAndFinishNow()` at most once. Empty chunks are rejected before AVAudioPCMBuffer construction and no unsafe buffer address is force-unwrapped. First Listen prepares the optional Apple asset before opening the microphone, so a cold wait cannot accumulate an unbounded capture backlog.
9. **Measured comparison (same 60 s of a real EN meeting, system channel, M4 Max)**:

| | Parakeet v3 (CLI) | SpeechAnalyzer en_US (in-app) |
|---|---|---|
| first result | 1.13 s | **1.03 s** |
| finalization lag p50/p95/max | **0.07 / 0.68 / 0.72 s** | 0.47 / 0.82 / 0.82 s |
| emission | 36 append-only finals (small deltas: "uh", "and") | 9 sentence finals + **150 volatile** (replace) |
| final chars | 461 | 603 |
| style | clean | verbatim with disfluencies ("uh") |
| with wrong locale (es_CL over EN) | — | same latency (p50 0.16) but garbage text → detecting language BEFOREHAND matters |

Historical M12 interpretation: both engines stayed below 1 s p95 finalization
lag in this one sample; Parakeet finalized sooner in that measurement. This is
not a current cross-engine quality ranking or evidence for changing the serving
engine. SpeechAnalyzer supports volatile results and custom vocabulary, but
**on-device does not mean no download**: `ensureAssets` resolves a supported
locale and invokes `AssetInventory.assetInstallationRequest` /
`downloadAndInstall` when its Apple-hosted model is missing. Availability depends
on the OS, hardware, locale, and installed assets. Apple's
[SpeechAnalyzer introduction](https://developer.apple.com/videos/play/wwdc2025/277/)
describes that asset lifecycle. D554 now supplies an **optional**, explicitly
selected serving adapter without changing the default Parakeet engine. It
requires macOS 26, a fixed en/es language, and an already-installed equivalent
Apple locale; the read-only probe never calls `AssetInventory`. A separate
Settings action owns any download. The adapter marks range revisions, shows
volatile text only in a bounded ephemeral preview, and passes only monotonic
finals to the append-only caption coalescer. Invalid/overlapping final ranges
or an unconfirmed tail fail the stream, so meeting capture requests durable
recovery instead of keeping a provisional phrase. The analyzer feeder
rejects a nonempty chunk it cannot convert, instead of silently skipping that
sound. The meeting attacher maps results to the captured feed's hardware
channel, not the OS engine's microphone-only label. Synthetic EN/ES call-site
tests cover these contracts;
the historical one-file M12 timing is **not** a current bilingual quality,
memory, or thermal qualification for adopting Apple Speech as default.

## Caption coalescer — `CaptionCoalescer` (used by the app)

The newest row grows while the channel keeps speaking: mid-sentence pauses ≤ 6 s stay in the row, continuation < 2 s after a closed sentence flows on the microphone, but on `system`/`room` the pause after a sentence splits earlier (0.6 s) so two consecutive remote participants appear as two `Ellos` rows even before refine. Hard split at 280 chars. Closing is delta-driven (silence alone never closes a row); the Apuntador's D138 endpointer compensates on the intelligence side by consuming the open remote row after 2.0 s of delta silence, without touching this coalescer. Deltas without lexical content are discarded except final punctuation that completes an existing row (an isolated `"."` does not create `Yo: .`). Stable row identity (id/startTime are preserved) → SwiftUI does not rebuild, and translation consumes closed rows. The direct-channel echo replacement exception below can reopen a preceding row; closed does not universally mean immutable.

The merged live projection also applies a bounded twelve-row cross-channel
admission rule (D131). Matching microphone spill is dropped when recent direct
system or room speech already exists; a delayed direct row replaces a matching
microphone copy only while that mic row is still newest and open. Removing that
tail may expose a preceding remote row which the incoming delta then extends;
the list shrinks and a previously closed row changes. `apply` returns the earliest
written row index, or `nil` when admission leaves the list unchanged (D545).
Rows before the returned index are unchanged. Existing meeting cursor consumers
still need the focused revision audit recorded in GAPS. Older microphone rows are
never removed by this rule. One-word acknowledgements always survive. An exact two-word copy is
admitted as bleed only when the microphone and direct timelines truly overlap;
three contiguous words at either rolling edge can reject a longer noisy copy.
Sequential acknowledgements and distinct overlapping speech remain. Raw
channels and finalized audio stay unchanged. A separate presentation
projection groups consecutive microphone rows or the same stable live voice
without changing source rows, translations, Companion evidence, or rolling
summary cursors. Generic `Them` never groups because it may still represent
two different voices. This projector owns its 150-source-row tail rather than
relying on a particular view caller. The controller still keeps every admitted
caption for Stop and recovery. The separate five-minute talk-balance cue caps
its candidate scan at 1,024 closed rows before applying the time window, so
live presentation work does not grow with meeting duration.

## Live translation lanes (D128)

The source transcript remains a multilingual sequence. For each closed row,
`LiveTranslationRouting` first trusts its persisted BCP-47 language. If that is
absent, a local `NLLanguageRecognizer` fallback requires at least 12 letters and
confidence of 0.65; shorter or uncertain rows remain exactly as spoken. Rows
already in the selected target language are also left untouched.

Eligible rows are grouped into one explicit source-to-target lane at a time.
The macOS adapter constructs `TranslationSession.Configuration` with both
languages; it never supplies a nil source and therefore never delegates source
selection to a framework modal during the meeting. Download consent belongs to
that exact pair. Switching the target cancels and fences old work, clears
translated rows, unsupported-passthrough IDs, active source, and consent, then
resolves the new lanes from the original transcript. An unsupported pair keeps
its closed rows exactly as spoken and marks them handled, allowing routing to
advance to later supported languages while the UI reports partial support.
The newest growing row can translate before another speaker closes it once it
has enough language evidence. Its stable ID is paired with the exact translated
source text, so another request is admitted after at least 18 characters of
growth or a sentence boundary rather than leaving a stale partial translation.
`TranslationSession.translate(batch:)` responses publish as they arrive. A
labeled green language block visually separates translated text from the
spoken row. Routing and state transitions have deterministic mixed
Spanish/English, same-target, unknown, unsupported-then-supported, consent,
cancellation, and stale-result tests, including growing-row revisions.

### Signal-driven live translation (D169/D433)

The active lane subscribes once to a recording-owned `LiveTranslationWakeHub`.
New captions, live-speaker splits, target/source changes, pair consent, and
unsupported-passthrough updates broadcast a content-free invalidation signal.
Each subscriber buffers only the newest wake. Idle, download-gated, and
unsupported lanes await that signal rather than polling every 300 ms; only
actual Apple framework execution errors use deterministic 1, 2, 4, then
8-second capped retry backoff. Installed pairs start without repeat consent;
downloadable pairs wait for exact pair-scoped consent and one preparation
attempt; unsupported pairs remain visible. Preparation failure returns to the
consent boundary instead of opening an automatic retry loop.

Routing examines the newest 60 rows as an explicit live-context window and
sends no more than eight chronological rows in one framework request.
Successful batches drain immediately through another bounded request. Every
iteration keeps the full source/target fence. Result admission additionally
requires the current row UUID, exact requested source text, and source language
to match. Duplicate current row identities, blank translations, and partial
batches fail closed and cannot complete the batch; this prevents a late result
from flashing over a newer form of a still-growing row.
The final controller boundary also checks the caller's cancellation state,
not just its pair: choosing the same pair again does not authorize an old
cancelled callback. Lane selection, unsupported IDs, rendered rows, state, and
download-consent revocation share this rule. Cancellation before provider work
or during a streamed batch ends the task without claiming a provider failure;
ordinary preparation failures continue to require fresh explicit consent.
Rows that fall outside the live window before translation remain in their
spoken language. Source captions, final transcript evidence, audio capture,
and Refine are independent from this optional relay.

## Vocabulary — `VocabularyPrompt`

`parse()` (comma-separated, trim, discard empty terms; callers own deduplication) and `text()` (natural EN/ES sentence according to the homogeneous spoken language). Sources: app Settings (UserDefaults `customVocabulary`, list editor), CLI `--vocab`, and opt-in learned corrections (`learnedVocabularyCorrections` via `VocabularyCorrectionEngine`). Learned corrections are described below. **VocabularyMiner** (pure, 6 tests): mines domain-shaped terms (acronyms, letter+digit codes, CamelCase — never ordinary capitalized words) that recur ≥3 times in the last 12 transcripts and suggests them as chips in Settings → Vocabulary. **Review-before-adding flow** (field case: the miner suggests what Whisper HEARD — it suggested "Qord2M" when the real term was "Kord2m"): the chip preloads the text field to correct the spelling and confirm with Add; ✕ rejects it forever (`vocabularyRejectedSuggestions` in defaults, excluded by the miner); adopting an edited version also rejects the raw misheard form so it does not return. It does not run under XCUITest to avoid shifting the layout asynchronously. Consumers: WhisperEngine (promptTokens only when the language is homogeneous), summaries (glossary, spec 04). **Live Parakeet has no bias hook** — refine and learned corrections fix the record.

**Learned corrections — `VocabularyCorrectionEngine` / `VocabularyCorrectionMatcher` (PortavozCore).** When a user fixes a 1–3 word mishearing in `TranscriptCorrectionEditor`, an unchecked-by-default checkbox offers **"Remember “wrong” → “right” for future meetings"**. Confirming stores the pair in UserDefaults `learnedVocabularyCorrections` (JSON; removable in Settings › Audio › Vocabulary), tagged with the corrected row's language, else the meeting's homogeneous language; rules saved before languages were recorded decode with no language and apply everywhere. The preferred spelling joins the Whisper/summary glossary only through `mergedVocabulary` — it is never copied into `customVocabulary` — and `wrong` is excluded from mining suggestions.
- **What may be learned.** Tokens keep tech symbols (`.NET`, `C#`, `C++`) and lose only sentence punctuation. A new candidate is rejected when the misheard side is only common EN/ES words (`esta`, `no`, `de la`…), when the fix contains the misheard phrase as a word (`visual → Visual Studio`), or — unless the misheard side has a digit, a symbol or a capital after a word's first letter, or starts with a capital mid-sentence (a name: `con Jose → con José`, `Ana → Anna`) — when it only adds or removes accents (`publico → público`, also `Publico → Público` at a sentence start), only capitalizes word starts (`mark → Mark`), or is a single word under four characters. Fixes to an all-caps or inner-capital spelling are exempt from the last two checks (`api → API`, `ios → iOS`). A capital at a sentence start (first word, after `.`/`?`/`!`/`…`, a line break, or an opening inverted mark) is treated as ordinary, so a name fixed only at a sentence start (`Jose dijo → José dijo`) is not offered; fixing it once mid-sentence teaches it. A mid-sentence name also skips the common-word check.
- **Rule set.** One rule per misheard form (case-insensitive, NFC). Adding `A → B` drops any rule whose misheard form is `A` or `B` (so learning the reverse replaces the original) and rewrites `X → A` to `X → B`; no rule's output is another rule's input, so chains and cycles cannot form. Teaching the same fix in a second language makes it apply to every language. At most 200 rules, oldest evicted. Loading applies only structural checks (identical sides, empty or overlong text, a fix containing its own misheard phrase, chains), so rules saved under earlier learning rules keep working; decoding skips unreadable entries individually.
- **Application.** A prepared matcher compiles one case-insensitive regex per language scope (all rules, unscoped rules, and unscoped plus each language) once per run. Text is NFC-normalized and matched once, longest phrase first, with `[\p{L}\p{M}\p{N}_]` boundaries, so replacements never touch substrings, decomposed letters, or each other's output. A scoped rule applies to a segment whose language — its own, else the transcript's homogeneous language — matches; when neither is known (mixed meetings), every rule applies.
- **Where.** Stop applies explicit rules plus `VocabularyNormalizer` (0-shot casing, split compounds, spoken dot terms, and safe EN/ES phonetic matching ported from Secreteo's MIT vocabulary normalizer, with `NLEmbedding` dictionary guards and URL/email/path/handle protection) to live captions inside `StopRecording` (off the main actor, before attribution and persistence; `StopRecordingRequest.vocabularyCorrections` + `glossaryEntries`); post-capture recovery transcription, Whisper Refine and audio import apply them to `FileTranscription.segments` on the concurrent executor (`applyingLearnedCorrections(_:glossary:lexicon:)`; `text` stays raw). Whenever a rule or normalizer changes `segment.text`, the original text is preserved in nullable `segment.rawText` (schema v73; untouched rows stay `NULL`; diarization splits deal it across pieces like `text`; it never leaves the Mac: `TranscriptSegment` does not encode it, and a sync refresh keeps the local value). `.person` glossary entries and untyped terms migrated from the flat list (not yet in the typed glossary JSON; Settings shows no kind for them) only match exactly (case or accents), so a nearby real name ("Daniel" for "Daniela") is never rewritten. Glossary aliases and then learned rules run first (a learned rule wins a shared key); a learned spelling that differs from a glossary term is shielded from 0-shot normalization. Terms starting or ending in punctuation (`.NET`) are prompt-only, a plain-capitalized term or a short acronym never recases a dictionary word (`Go` leaves "go", `IT` leaves "it"), a plain-capitalized phrase of dictionary words never rewrites ("Don’t"), and two dictionary words never join into a camelCase term ("linked in" stays; "git hub" and "type script" need an explicit alias). On a host without English or Spanish `NLEmbedding` assets (`VocabularyLexicon` answers `nil`), every dictionary-gated step stays off by design: no recasing of plain-capitalized terms or short acronyms, no fuzzy or phonetic match, and no join of space-separated words; distinctive spellings (`github` → `GitHub`), aliases and learned rules still apply. FluidAudio 0.18.7's single-token TDT `setCustomVocabulary` stays off by default (GAPS T34). Live captions on screen during recording, existing meetings, and the CLI are not rewritten.

## Known limitations

1. Live Parakeet degrades with non-native accents (verified: an accented EN contribution was garbled live; the same audio through Whisper was clean) — current response: refine.
2. ~~System-wide dictation in the macOS app~~ — **MOVED**: Secreteo owns
   dictation; Portavoz keeps only the 1.x legacy retention (spec 06).
3. ~~Quantized Whisper models not yet in the catalog~~ — **DONE (M12)**:
   **626 MB** variant (`whisper-large-v3-626mb`, 17 artifacts sha256-pinned to
   the same argmax commit as turbo) for low disk space.
   `WhisperEngine.loadPrepared(_:)` loads the verified descriptor selected by
   `AppServices.acquireWhisperRuntime`; the "Whisper compacto" toggle
   (Settings) selects the compact descriptor, while the recommender enables it
   when low disk space is detected. Refine freezes that selection for its whole
   operation, and Turbo remains the default.
4. ~~FluidAudio pinned by revision `c367a18e`~~ — **RESOLVED**: `Package.swift`
   requires an exact reviewed release, not a revision and not a minor range
   (D516); D539 admits 0.15.8 after matched call-site, DER, latency and memory
   evidence, while gap T35 records the rejected stock 0.16.1 package.

### Idle retention is separate from engine identity (D526)

The explicit app memory profile only schedules existing runtime releases. It
cannot change a pinned Refine/Import descriptor, revoke a live-speech lease,
remove verified model assets, or change ASR windows. The actual Whisper resolver
accepts an injected defaults store for characterization; absent and malformed
legacy compact preferences preserve their previous resolution without writes.
Catalog RAM numbers are advisory host guidance, not measured engine footprints.
