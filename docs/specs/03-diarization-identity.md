# Spec 03 — Diarization and identity (DiarizationKit + naming)

Status: implemented; the upstream FluidAudio 0.18.5 pin (D692) awaits matched diarization evidence; real-meeting field limits remain explicit. Decisions: D5 (structural Me), D17 (threshold), D21 (voiceprint + verified names), D46 (degradable external-audio attribution), D47 (reviewable refine attribution), D48 (application-owned initial Stop request), D49 (recording-scoped Start runtime), D65 (accepted Refine transcript provenance), D86 (explicit canonical people), D103 (terminal diarization and local-voice workflows), D104 (application-owned durable attribution policy), D105 (application-owned participant voice memory), D106 (application-owned app enrollment), D107 (application-owned verified name suggestions), D133 (stable split lineage), D148 (content-free resource measurement), D164 (process-owned model residency with fresh sessions), D303 (session-clock-anchored live windows), D357 (fail-closed encrypted identity recovery), D516 (reviewed exact speech-engine pin), D539 (evidence-backed FluidAudio 0.15.8 upgrade), D559 (explicit token authority, now upstream), D692 (upstream FluidAudio 0.18.5 pin, field evidence pending), D728 (word-timed speaker attribution over contiguous turn tiles).

The shared FluidAudio dependency is pinned to the reviewed upstream release
`0.18.5` (`84f3724aa6fd7b53cb90360270acdf0276665fb4`, D692), retiring the
temporary D642 fork. Curated model hashes (WeSpeaker 256-dim embeddings), the
0.45 clustering threshold, `voice-gallery.enc` compatibility, and per-operation
speaker/session ownership are unchanged. Upstream `0.18.5` left the online
`DiarizerManager` contract unchanged; a recording that is not 16 kHz mono resamples at the
SDK's default medium mastering quality before diarization. D539's 7.6% public AMI
DER at the 0.25-second collar and batch/live two-speaker checks are historical
0.15.8 evidence, not transferable qualification. The earlier stock/fork comparison
retained 7.6% on that same public fixture and collar (miss 3.7%, false alarm
1.3%, confusion 2.6%; two reference and hypothesis speakers), and the live and
batch two-speaker model paths passed without changing calibration. That evidence
belongs to the retired fork: the upstream 0.18.5 pin has not rerun AMI or the
live/batch two-speaker checks yet (GAPS, "Upstream FluidAudio 0.18.5 awaits
matched field evidence"). None of these local checks establish general field
quality, process-resource parity or hosted qualification.

External-audio import acquires the optional diarizer once after required
transcription (D532). Preparation or inference failure produces honest
unattributed segments; cancellation instead stops publication. The app keeps the
same verified model and residency lease adapters. This does not evaluate model
quality or change recording/refinement attribution.

## PyannoteDiarizer — `Sources/DiarizationKit/PyannoteDiarizer.swift`

- pyannote community-1 (segmentation) + WeSpeaker v2 (embeddings) via FluidAudio; 10 sha256-pinned artifacts (~14 MB). `DiarizerModels.load(localSegmentationModel:localEmbeddingModel:)` loads from explicit paths and **never downloads** (unlike `AsrModels.load`).
- Streaming in 10 s windows with `atTime` (the internal `SpeakerManager` keeps S1/S2… stable across windows) + batch `diarizeFile`.
- **`DiarizationWindowCutter` owns where a window sits on the timeline.** Live
  diarization attaches only once system levels arrive and the runtime is
  acquired — after capture has begun — and reads an `AsyncStream` with
  `.bufferingNewest(128)`, which drops audio under back-pressure. Counting
  consumed windows therefore placed every live turn earlier than it happened
  and drifted further with each drop, against the very captions
  `LiveSpeakerLabeler` relabels. Windows are anchored to `AudioChunk.timestamp`,
  the session clock the capture layer stamps (and already pads across
  output-switch gaps with silence). A chunk that does not continue where the
  held buffer ends — beyond a 0.25 s tolerance for resampling rounding —
  releases that buffer as its own window rather than splicing a jump cut into
  one window. The gap is measured between chunk timestamps, never against how
  many *resampled* samples are held: the resampler's output count is not an
  exact function of elapsed time, so measuring against the buffer would
  accumulate its rounding until a contiguous stream read as a drop. The cutter is pure and synchronous, so the timeline is tested
  without the model.
- **`clusteringThreshold = 0.45` (D17) — DO NOT RAISE**: FluidAudio's internal wiring multiplies by ×1.2 (effective cosine distance 0.54). Measured calibration: at 0.50 the AMI sample already merges its 2 real speakers (DER 7.6% → 49.8%); but in a real remote meeting 0.45 fragments (11 clusters where there were ~4; distances 0.55–0.64). Fragmentation is addressed post-clustering, not with the threshold.
- **`sanitizeTurns`**: labels that appear only in the last window (zero-padded by the model) with quality < 0.35 are discarded — the final window routinely produces a phantom speaker (q ≈ 0.2). "Me" is never touched.
- **`mergeMicroClusters`** (batch/`diarizeFile` only): labels with < 15 s of total speech yield each turn to the temporally nearest major label. Verified: real meeting 11 → 4 speakers; AMI unchanged (7.6%). Biometric rules: "Me" never absorbs or is absorbed (a phantom Me would contaminate action item owners); with no majors available, turns remain unchanged (short meeting ≠ fragmentation). 6 tests.
- One instance = one session (SpeakerManager accumulates the voice base): different meetings do NOT share a diarizer.
- **Do not calibrate with TTS**: `say` voices share a vocoder and are nearly indistinguishable to WeSpeaker. Calibration fixture: `sample.wav` + `sample.rttm` from pyannote-audio (real AMI, 2 speakers, public ground truth).
- D148 measures verified pyannote load, actual user-initiated or post-capture
  inference, and idle release at app-owned operation boundaries. It does not
  expose meeting, speaker, voiceprint, file, model, or error identity, and it
  changes neither the 0.45 threshold nor lifecycle ownership.

### Process-owned model residency (D164)

`PyannoteDiarizationRuntime` retains only the verified segmentation and
embedding `MLModel` pair. `AppServices+DiarizationModels` is its sole
production owner and coalesces concurrent preparation through the resource
residency ledger. Every consumer receives an exact active-use lease and must
end it after inference; release cannot begin while any live, batch, Refine,
Import, enrollment, or voice-memory operation remains active.

The runtime is not a shared diarizer. `makeDiarizer` constructs a new
`DiarizerManager` and speaker database for every operation while reusing the
loaded Core ML weights. The operation samples its current optional voiceprint
into that new session. Durable post-capture work carries the exact sampled
voiceprint from fingerprint validation into execution instead of re-reading
mutable enrollment state. Speaker clusters and enrolled identity therefore
never leak from one meeting to another, and changing the encrypted voiceprint
does not require reloading model weights. Failed optional preparation or
inference preserves the existing honest unattributed behavior.

Load publication and first-use acquisition are one MainActor transition;
cancelled joiners return their token. Release detaches the model pair only
after the ledger admits an idle family and restores it if exact confirmation
fails. Verified files and the standalone CLI remain independent. The existing
600-second idle fence remains measured policy rather than being changed in
this migration.

## Attribution — `SpeakerAttributor` (pure functions)

- Mic channel → "Me" (hardware truth, D5). System channel → turn with the greatest temporal overlap.
- Multi-turn segments (`merged.count > 1`) check `TranscriptSegment.wordAlignment`
  (`SegmentWordAlignment`, fixed precedence `rewritten → noWords → interpolated → nonFinite → textMismatch`, D728).
  When `.aligned(let words)`, words are assigned across contiguous turn-boundary
  tiles (`cuts[0...merged.count]`) via `TimedWordIntervalAlignment.assign(_:to:edgeTolerance: .infinity)`,
  empty tiles are absorbed into adjacent non-empty pieces, and adjacent pieces
  sharing the same `voiceLabel` merge — collapsing `[S1, S2, S1]` with an empty
  middle turn back into a single piece that preserves the source `segment.id`
  and `segment.words`. Multi-piece word-timed output propagates `words` and
  preserves exact `TimedWord.joinedText` (Latin and unspaced CJK) and contiguous
  bounds. Segments without aligned word timings (including live captions,
  interpolated windows, or vocabulary-rewritten text) fall back to proportional
  word distribution, retaining `rawText` alignment via `TranscriptWordAlignment.rawShares`.
  The first non-empty child retains the source segment ID and later children
  receive fresh IDs, preserving provenance and consumer identity without
  conflating the new pieces. A turn nested inside another voice's longer turn
  gets its own piece, and the outer voice resumes after it; pieces stay
  time-ordered and non-overlapping however many voices overlap. No turn →
  unattributed (honest, editable in the UI).
- `SpeakerAttributor.Attribution` carries content-free `AttributionMetrics`
  (`multiTurnSegmentCount`, `wordTimedCount`, and per-reason fallback counts),
  reported through `TranscriptProcessingDiagnostics.recordSpeakerAttribution`
  from `RefineMeeting`, `ProcessPostCaptureJobs`, and `ImportMeeting`.
- Word timings persist locally in schema `v74` (`segmentWords`, D728) for
  eligible `.system`/`.room` word-aligned segments and are hydrated only by
  `MeetingStore.postCaptureDetail(_:)`, the read every post-capture job uses;
  only diarization consumes them. Recordings transcribed by the post-capture
  Parakeet job (no live captions, or a recovered live transcript), Refine and
  Import with Cohere Transcribe 2.0, and CLI `diarize`/`summarize` with
  Parakeet therefore attribute multi-turn segments by word timestamps. Stop
  diarizes live captions directly and no live engine emits words, so
  live-caption recordings still fall back with `noWords`. Whisper Refine and
  Import keep `WhisperEngine.defaultWordTimestamps = false` (opt-in only,
  falling back with `noWords` by default) because paired Apple Silicon
  benchmarking showed WhisperKit's `wordTimestamps: true` mutates decoder
  `seek` and alters transcript text (D728, `docs/GAPS.md`).
- Turns labeled "Me" (voiceprint on the system channel) are merged with the user's identity.
- Segments resolve against a `TurnIndex` — the turns sorted once with a running
  maximum-end prefix — so each segment inspects only the turns that can
  overlap it (two binary searches) instead of the whole meeting (D503).
- `TranscriptWordAlignment.rawShares` lives in `PortavozCore` so speaker-turn
  slicing and capture-discontinuity splitting share one `rawText` alignment
  algorithm. Before attribution in `ProcessPostCaptureJobs` and `RefineMeeting`,
  `TranscriptDiscontinuitySplitter.split(_ turns:captureReport:)` subtracts
  recorded `.system` discontinuities from `SpeakerTurn`s so turns never bridge
  padded silence. Live diarization (`RecordingController`'s `diarizerStream`)
  uses `.bufferingNewest(1_024)` to match the system tap's 512-frame callback
  cadence (~10.9 s headroom, D725).

Standalone terminal diarization enters `ApplicationKit.DiarizeAudioFile`.
ApplicationKit owns file admission, threshold forwarding, elapsed-time policy,
fresh meeting identity for optional transcript attribution, and attributed
speaker/segment results. The executable processor owns pinned model loading,
the optional encrypted local voiceprint read, pyannote inference, and the
Parakeet attribution pass. The command retains only argument parsing and the
existing turn/transcript rendering (D103).

For external audio, `ApplicationKit.ImportMeeting` prepares Whisper and the
reusable diarization model pair independently. Its processor retains one
diarization lease and one fresh session through transcription and attribution;
the second preparation request is idempotent. If no usable runtime remains or
inference fails, the workflow installs the full transcript with no invented
speakers or speaker IDs. Storage then commits the meeting, any attributed
cast, and all segments atomically (D46).

For the in-app quality pass, `ApplicationKit.RefineMeeting` asks its processor
port to diarize only a non-silent system channel after Whisper succeeds. A
diarizer error is degradable and publishes a review draft with the full honest
transcript but no invented speakers or speaker IDs; `CancellationError` is
explicitly rethrown so a canceled quality pass cannot surface a draft. The
draft carries the transcript revision used for attribution. If accepted,
StorageKit validates every speaker/segment identity and speaker reference,
then replaces cast, transcript, language, and revision atomically; a stale
draft or invalid child preserves the current aggregate (D47). The accepted
segments also link to Refine's composite Whisper generation run in that same
transaction. Inline best-effort diarization does not yet receive a separate
run/artifact link; D65 records the coherent transcript operation without
misrepresenting diarizer failure as transcript failure.

Accepted Refine speakers are fresh meeting observations with fresh IDs. They
never inherit a name or a D86 person link by label, display name, alias, or
voice suggestion. The one carry-over is the same speech on the same audio
(D698): `RefinedSpeakerNameCarryOver` (pure) gives a new remote voice the
name and person of the named voice whose speech covers at least
`minimumShare` (60 %) of the new voice's speech and at least
`minimumOverlapSeconds` (2 s), heaviest overlap first, one name per voice and
one voice per name. A voice Refine split keeps the name on its larger half; a
merge of two named voices keeps neither. `Me` is never renamed. The rule runs
inside the refined-cast transaction (D701), against the live cast and its
corrected reading, so a rename made during the run, merged voices and moved
lines are what count, and it fills only voices the draft left unnamed. The
draft keeps its new voices unnamed and reports `oldNamedSpeakerCount` and a
forecast `namedSpeakerCount`, which the review sheet shows as "Named voices".
An automatic name the old voice still shows moves its applied proposal to the
inheriting voice, so its Undo survives. `applyRefinedCast` keeps the name but
drops a link to a person forgotten while the draft was under review.

The apply transaction also writes the `speakerNamingPending` marker, as any
published diarization does. `ApplyRefinedMeeting`, composed in the app with
the post-capture naming pass, then reads the installed cast and runs that pass,
which settles the marker; the progress step `namingSpeakers` ("Naming the
voices…") shows only when a remote voice is still unnamed. It returns the
cast it produced, so the summary regenerated after Refine reads the new names.

## LIVE diarization — `LiveSpeakerLabeler` (Jul 2026)

Field request: two remote voices speaking one after the other were merged into a single live "Ellos" row — it was not apparent that they were two people. Pipeline:

- `RecordingController` holds one diarization runtime lease and feeds the system channel to a **DEDICATED instance** of `PyannoteDiarizer` (fresh SpeakerManager per session — the durable post-capture pass remains uncontaminated) via `diarize(AsyncStream)`, in 10 s windows; inference runs on the diarizer actor while the process-owned Core ML weights remain pinned.
- With each turn, `LiveSpeakerLabeler.relabel` (pure, idempotent, 7 tests)
  relabels CLOSED system rows: a row that crosses two voices is **split** at
  turn boundaries (reuses `SpeakerAttributor`, proportional word
  distribution), and each piece shows its **S1/S2** pill (or "Me"→"Yo" via
  voiceprint). The last row (still growing, a coalescer invariant) is never
  touched; rows without a covering window remain "Ellos". The first split
  piece keeps the source row ID so existing Companion evidence and translation
  identity remain valid; additional pieces receive fresh IDs and are picked up
  by live translation and the identity-based rolling-summary cursor (D133).
- `LiveVoiceStage` (ApplicationKit, D673) turns the same labels into per-voice live turns, talk seconds and one-second voice columns for the recording stage; it reads labels and never writes them.
- Live labels are **ephemeral hints**: after Stop's durable handoff, the process-scoped batch pass (`diarizeFile` + micro-cluster merge + attribution) remains the truth and reattributes everything from the file; live S-numbers do not have to match the final ones.
- Best-effort: if the models fail to load, the feed closes (an entire meeting is not accumulated in memory), and captions remain "Ellos" as before.
- **Verified with a real meeting** (Jul 2026): the streaming path found ≥2 voices in the first 4 min of the system channel and processed them in 2.4 s (~100× real time) — gated test `testLiveStreamingPathFindsMultipleVoices`.

The private `StartRecordingRuntime` creates exactly one recording-scoped
voiceprint task after reservation and keeps it inside the opaque active
session. `RecordingController` awaits that same future for live diarization;
`ApplicationKit.StopRecording` receives the same value for the exact durable
operation. Stop cancels the read only after the handoff completes, so live and
batch identity cannot accidentally sample different enrollment state (D49).

## Voiceprint — `VoiceprintStore` (D8/D21)

- 256-dim WeSpeaker embedding from ~12 s of voice alone (the source audio is NOT retained). AES-GCM encrypted; the key is ONLY in Keychain (`app.portavoz.voiceprint-key`). `VoiceprintStore` receives the Core `SecretStoring` port from app/CLI composition and never imports or constructs Keychain. Its default file lives under `Portavoz/voiceprint.enc` in the platform Application Support container, so an eventual iOS app remains inside its own container without a macOS-home fallback. An existing ciphertext with a missing or malformed key throws a typed storage error; `save` cannot create a replacement key or overwrite that file. AES-GCM serialization is guarded rather than force-unwrapped. `delete()` is the only recovery boundary that destroys the file + key and permits a fresh enrollment. It is never synchronized (reenrollment per device).
- Enrollment: app (Settings → "Enroll my voice", 12 s) or CLI `voice enroll --file <wav>`. Every path enters `ApplicationKit.ManageLocalVoiceIdentity`. CLI enrollment admits a source file. Settings requests a fresh echo-cancelled capture; Onboarding either reuses its already captured first-listen sample or requests a fresh raw capture. The workflow bounds capture to 1...60 seconds, requires at least four seconds of finite sample data, emits typed capture/extraction/persistence progress, and writes only after extraction succeeds. App composition retains microphone lifetime, exact capture mode, guaranteed stop, one process-owned verified model-pair lease, transient extraction, and encrypted Keychain-backed storage. Saving or deleting identity does not invalidate weights because every future operation samples the current value into a fresh diarizer. A failed delete remains visible and does not clear the enrolled state. Disposable UI-test composition never reads or mutates the host identity. Status and delete never load a model or read source audio (D103/D106). The diarizer loads the enrolled value with `initializeKnownSpeakers(isPermanent: true)` → reserved cross-channel "Me" label (hybrid meetings: your voice arriving through the room/system is also yours).

## Voice numbering and split voices (D691)

`diarizeFile` ends with `renumberedByFirstAppearance`: surviving voices are
S1, S2, … in the order they first speak, so merges no longer leave "S4, S11,
S2"; "Me" keeps its label. `VoiceMergeAdvisor` (pure) visits voices from most
to least speech; each one either folds into an earlier kept voice (cosine
distance ≤ 0.40, next kept voice ≥ 0.08 farther) or is kept, so suggestions
never chain. `ManageMeetingVoiceMemory.mergeSuggestions` extracts voiceprints
for every remote voice not already folded, ranks named voices ahead of talk
time so an unnamed voice folds into a named one, drops pairs the person named
differently, and returns label pairs with their distances.
`MergeMeetingVoices` applies `.merge(voice:into:)` as one speaker correction
per line (restore when the line already belonged to the target) and
`.separate(voice:from:)` as restores; `MeetingVoiceMerges.merged` reads which
voices are folded from the live corrections. `portavoz-cli
bench-voice-distances --file <wav>` prints per-voice speech and pairwise
distances without content.

## Remembered participant voices (Jul 2026) — cross-meeting naming

Field request: remember a participant's voice across meetings to autosuggest their name. STRICTER rules than for the user's own voiceprint (storing third-party biometrics is more sensitive, D8):

- **`VoiceGallery`** (`voice-gallery.enc`, same pattern as VoiceprintStore: AES-GCM, key only in Keychain service `app.portavoz.voice-gallery-key`, never sync). It receives the same injected Core secret port. A voice is added ONLY through an explicit gesture: the "Remember X's voice?" chip that appears after confirming a name (manual rename or applied chip), then a sheet that requires confirming the person knows and choosing 6 months, 12 months or no expiry (`VoiceConsent`, D706). Expired voices are never returned and are purged on the next read, and the app reads the gallery at every launch; a failed purge is logged and retried. A gallery with consent or an expiry is encoded as `{formatVersion: 2, voices}`, which earlier releases refuse instead of stripping; one without keeps the bare array. `VoiceAutoNamingPreference` decides whether a clear match names a speaker before the summary: latched at launch to on when a gallery already exists, off otherwise. Rerecording someone REPLACES their embedding (one per person, case-insensitive). Every read that observes an existing payload and every complete remember/remove/reset transaction holds the content-free `voice-gallery.lock` BSD lease; an empty fast-path can linearize before a concurrent first save, while mutations always recheck inside the lease. Independent store values and current D358-capable stable/Dev/CLI processes sharing that file therefore cannot observe or publish a partial read-modify-write. BSD locking is advisory: a still-running pre-D358 binary does not participate and must not mutate voice identity concurrently. The own-voice store follows the same rule through `voiceprint.lock`; both sidecars are no-follow, mode `0600`, and remain after payload deletion so reset cannot cross a concurrent save. Every remember/remove mutation must first decrypt and decode the authoritative gallery while still holding that lease; missing or corrupt key material, unreadable ciphertext, authentication failure, decoding failure, or lock acquisition failure propagates without replacing the file or key. Individually removable from Settings → "Remembered voices" (row trash button, context menu or VoiceOver action, each behind one confirmation), and "Forget all voices" is the only recovery boundary that destroys the file + key in one action. Settings list and delete actions enter `ApplicationKit.ManageRememberedVoices`; its presentation projection carries identity, name, and creation date but never an embedding. The app adapter performs gallery reads and writes on a utility executor so the encrypted file, advisory-lock wait, and securityd cannot block MainActor. The synchronous transaction finishes even if its awaiting task is cancelled; cancellation does not split ciphertext from its key. Initial loading has a rendered lifecycle anchor, and read/destructive failures stay visible with explicit retry/reset while preserving any verified list. `-use-temp-store` returns an empty gallery and never inspects the host biometric file or key; the deterministic unavailable fixture is legal only behind that boundary.
- **`PyannoteDiarizer.diarizeFile(at:)` & `extractVoiceprints(fromFile:rangesBySpeaker:minimumSeconds:maximumSeconds:)`**: stream mono 16 kHz audio from disk in bounded chunks via `StreamingAudioFileReader` (10 s windows for `diarizeFile` and direct range-seeking up to 20 s per speaker for `extractVoiceprints`), keeping PCM memory bounded to one window on multi-hour recordings instead of decoding the entire file into RAM. `PyannoteDiarizationRuntime` and `PyannoteDiarizer` retain a shared-store `ModelStore.ModelLease` while loaded. Embeddings are transient: NOTHING is persisted here.
- **`VoiceMatcher`** (pure, 8 tests): its own cosine distance (outside FluidAudio — internal clustering does not work cross-meeting), threshold `maxCosineDistance = 0.54` (the same effective yardstick as D17 clustering; pending field calibration). Each speaker receives at most their closest voice, and each gallery voice is suggested for at most one speaker (two speakers cannot both be "Marta"). Degenerate embeddings (norm 0, different dimensions) never match. When the closest remembered name leads the next one by less than `minimumMargin = 0.05`, the speaker gets no suggestion; each match carries its `runnerUpDistance`. A suggestion is deliberately not an identity assertion. A stricter bar decides automatic naming (D611): `isAutoAssignable` requires distance `<= autoAssignMaxDistance` (0.35), a runner-up at least `autoAssignMinimumMargin` (0.10) behind when one exists, and `autoAssignMinimumSpeechSeconds` (10) of speech. The app logs only the distance, runner-up distance and speech seconds of each shown, accepted and auto-assigned match (`voice-suggestions` OSLog category, no names or labels, D76) so the thresholds can be calibrated from field use; an Undo is logged by source only (`speaker-naming`, D694).
- **Application workflow (D105):** `ManageMeetingVoiceMemory` loads one coherent detail, considers only unnamed non-user speakers, degrades gallery/extraction failure to no suggestions, and applies `VoiceMatcher` one-to-one. Each suggestion carries the speaker's remote-channel speech seconds (the same rows the voiceprint is cut from) and `isAutoAssignable`; the use case itself never renames a speaker. An explicit remember request must still identify a currently named non-user speaker; insufficient audio is typed and a gallery write failure remains visible. The app adapter owns recording-path resolution, one exact process-runtime lease plus a fresh extraction session, transient embeddings, encrypted storage, and disposable-test isolation.
- **UI (MeetingDetailView):** opening an eligible detail asks the route-owned
  `MeetingDetailModel` to evaluate each unnamed speaker once per visit (a
  speaker added later by diarization or Refine is evaluated when it appears;
  nothing is evaluated before the cast exists) and renders "S1 → ¿Marta?"
  chips with a waveform icon (the evidence is the voice, not the transcript —
  therefore it does NOT pass through `NameSuggestionFilter`). The model owns
  suggestion state and explicit actions/effects, removes a chip only after the
  rename persists, keeps a failed confirmation visible, drops chips for
  speakers that gained a name or left the cast, and never shows a dismissed
  chip again during the visit. On an opened meeting a match is always a chip,
  even one that clears the D611 bar; automatic naming happens only after
  capture (D694, below). SwiftUI does not read the gallery,
  resolve audio files, load a model, extract embeddings, or perform matching.

## Automatic names (D21/D107)

- `SpeakerNamer.suggestNames`: proposes label→name candidates for explicit
  review. `NamingExcerpt` builds the context: first 3 substantial interventions
  (≥25 chars) per speaker + lines that mention calendar candidates (whole
  name tokens, so "Ana" does not match "mañana"), chronological, capped at 2000 chars (a blind prefix overflowed the 4096
  window and saw only the beginning). Retry with an excerpt half the size if it
  still overflows.
- **Application workflow:** `SuggestMeetingSpeakerNames` loads one coherent
  meeting detail, excludes `Me` and already named speakers before optional
  work, obtains calendar candidates through a port, invokes an untrusted
  proposer, trims and deduplicates eligible labels, and independently verifies
  each normalized name as complete tokens in a real transcript line or calendar
  candidate. It derives typed evidence from that exact source and ignores
  generator-authored evidence prose. Missing meetings are typed; generation
  failure remains visible; no proposal mutates a speaker. `allowsModel: false`
  stops after the 1:1 calendar shortcut, so the no-model pass never reaches an
  engine.
  Verification hygiene (Jul 22 field fix): a name proposed for two or more
  DISTINCT speakers in one batch is evidence for none ("the name appears in
  the transcript" cannot pick between them); the owner's name — and any
  4+-character short form of its first token ("John" for "Johnny") — is never
  suggested for a remote speaker, because participants address the owner
  constantly; and names already carried by named cast members are taken. In
  the app, a voiceprint match additionally suppresses any text suggestion for
  the same label: biometric cross-meeting evidence outranks a model guess.
- **Engine routing:** the app proposer follows the selected summary engine —
  Apple Foundation Models (`SpeakerNamer`), embedded MLX (`MLXSpeakerNamer`) or
  local Ollama (`OpenAICompatibleSpeakerNamer`, same 300 s cold-load timeout as
  summaries) — through `SpeakerNamingRouter`. MLX runs only when its model is
  installed and Ollama only when the server lists the chosen model; otherwise
  the request falls back to Apple's on-device model (logged, content-free), so
  Suggest names keeps working as it did before routing. A setup error appears
  only when Apple Intelligence is unavailable too; a configured Ollama model
  with no fallback still makes its own attempt. MLX and Ollama share
  `SpeakerNamePromptCodec`: a JSON entry missing `label` or `name` is skipped,
  never the whole batch.
- **1:1 calendar shortcut:** candidates arrive grouped per matched calendar
  event (`MeetingNameCandidates`, from `CalendarAttendeeSource.attendeesByEvent`;
  events with no named attendee are dropped, and one invite seen in two
  calendars — same external identifier, or same start, end and attendees —
  counts once). `attendees(around:)` is the flattened, deduplicated result. When exactly one remote speaker
  is unnamed, exactly ONE event matched, one guest is left once the guests a voice
  is already named after are removed, and that event names exactly one
  eligible attendee (not the owner, not taken, case/diacritic-deduplicated),
  the workflow returns it as a calendar-candidate suggestion without invoking a
  model. `guestCount` is the number of distinct guest addresses over every matched
  copy, the user excluded: nameless people and unknown participants count one, a group
  two, and rooms, resources and the shared Google calendar that organizes an event
  none. It never comes from names, so two guests called the same, or one whose name
  can't be used (it starts like the owner's, or is a glossary entry), still count.
  Overlapping bookings and nameless guests never take the shortcut: their merged attendees
  go to the model and the normal verification. `CalendarAttendeeGroups.matched`
  decides who the guests are over every matched copy at once: an address any
  calendar marks as the user is the user in all of them (when none marks one, the
  only guest with the user's full name is the user; a name the user set as one word
  counts through the Mac account's full name when that starts with it), and an organizer missing
  from the attendees counts as a guest unless their address is already listed, or
  their name is and one of the two entries has no mail address. EventKit does not
  promise the organizer is an attendee. Its participant
  URL is read optionally; a guest without one counts alone.
- **Defense in depth:** `NameSuggestionFilter` also verifies the concrete
  Foundation Models output before the app adapter maps it into the application
  contract. The model has fabricated names with fabricated evidence, so neither
  layer trusts substring matches or prose evidence alone.
- `CalendarAttendeeSource` (IntegrationsKit) owns EventKit candidates and the
  explicit TCC request. It takes names only from the one calendar slot that
  `CalendarEventMatchPolicy.attendeeLookup` matches at the recording start
  (15 min early, 10 min overrun, 5 min back-to-back handoff; spec 06), so an
  adjacent meeting never contributes candidates. The route-owned
  `MeetingDetailModel` owns loading and
  suggestion state, removes a chip only after the rename persists, and keeps a
  failed confirmation visible. SwiftUI renders "S1 → ¿Ana?" chips with a
  localized transcript or calendar-candidate tooltip; one click applies. Only
  the deterministic evidence below is ever applied without a tap, and it can
  be undone. Accepted calendar candidates use
  `PersonAliasSource.calendarSuggestion`, not transcript provenance.
- **Naming from a stale surface:** `RenameMeetingSpeaker` (ApplicationKit) is
  the rename path for surfaces that show a snapshot, today Today's to-do rows.
  It types a missing meeting or speaker, refuses a blank name or the owner's
  name, then writes with compare-and-swap (`MeetingStore.renameSpeaker`). In
  that one write transaction the stored label and name must still match what
  the row showed, so a name set in the meeting detail is never overwritten
  (`alreadyNamed`), and no other live speaker in the meeting may carry the
  name (`nameInUse`); names compare case/diacritic-folded through
  `PersonAliasNormalizer`. Naming a speaker what it is already called
  succeeds without a write. Only after the write
  does it carry the name into the current summary, reporting `updated`,
  `unchanged` or `failed` instead of swallowing the rewrite. Meeting detail
  keeps its own rename actions for now (manual, suggestion and voice paths,
  clearing a name, and the remember-person/voice offers that follow them).
  Every rename carried into the summary, from either path, spares the same
  known longer names as Undo (`SummarySpeakerRename.knownNames`: the
  meeting's speakers, its calendar invitees and the owner), so renaming
  "José" to "José Pérez" leaves "José Luis" whole instead of writing
  "José Pérez Luis".

## Known names for naming (D699)

`ListSpeakerNameCandidates` (ApplicationKit) gives the meeting-detail name
sheet its list, read once per presentation: calendar invitees around the
meeting's start (read only with an existing grant, never in disposable
launches), names this meeting's cast carried before a Refine, remembered voices
(`VoiceGallery` names, none in disposable launches), confirmed people, and up
to 200 names given to remote voices in other live meetings, most recent
meeting first. `MeetingStore.storedSpeakerNames(for:recentLimit:)` reads the
last three in one transaction. `SpeakerNameCandidates.merge` keeps one entry
per `PersonAliasNormalizer` key from the first source that has it and drops the
owner. `matching(_:query:limit:)` ranks a typed prefix of the whole name, then
of a word, then a substring. `closeMatch(for:in:)` returns the known name
nearest a typed one within one edit, or two for names of eight or more
characters; it ignores exact folded matches and text under four characters.
Picking a name still goes through the ordinary rename, so the store's checks
are unchanged.

## Naming before the summary (D694)

- **`NameSpeakersBeforeSummary`** (ApplicationKit) runs from
  `ProcessPostCaptureJobs` right after diarization publishes the cast, before
  the summary job and the post-meeting action read it. It stops at once when no
  unnamed remote speaker exists. Each step's wait has a deadline on an
  injected clock and fails soft into a content-free report (`speaker-naming`
  OSLog category): calendar 30 s, model 90 s, and voice 30 s plus 10 s per
  unnamed voice, capped at 120 s, because extraction reads up to 20 s of audio
  per voice (`PyannoteDiarizer.extractVoiceprints`). Diarization does not keep
  its embeddings, so the voice step extracts them again. A deadline cancels
  the step's task, but work that ignores cancellation still finishes before
  the pass moves on: EventKit's `events(matching:)` is synchronous, and one
  voice's extraction runs to its end. The deadline therefore bounds the pass
  in the common case, not absolutely.
  1. **Voice:** `ManageMeetingVoiceMemory` matches; only `isAutoAssignable`
     ones (D611 bar) are applied.
  2. **Calendar 1:1:** re-reads the cast and applies
     `SuggestMeetingSpeakerNames.deterministicOneOnOneSuggestion` only with
     exactly one unnamed remote voice, one fully named event and one eligible
     invitee (owner from `RecordingController.companionOwnerName()` and taken
     names removed). Automatic passes read the calendar only with an existing
     grant and never prompt.
  3. **Suggestions:** when unnamed voices remain, the selected engine's
     proposer runs through `SuggestMeetingSpeakerNames`; verified proposals are
     stored as `suggested` and never applied. When everyone is named, leftover
     suggestions are cleared.
- **Resume:** the transaction that publishes a diarization, including a
  re-diarization or an accepted Refine, also writes a `speakerNamingPending` marker with its
  transcript revision (spec 05). A pass that reaches its end deletes the
  marker for the revision it found; a cancelled pass leaves it. The summary job
  calls `resumeSpeakerNamingIfPending` before it reads the cast and runs the
  pass only while a marker exists, so a quit or crash between diarization and
  the summary still names the speakers first, and the rename supersedes that
  summary job as usual. A meeting diarized before naming existed has no
  marker: a retried summary never names its speakers, and it gets chips only
  when opened. Without
  a summary engine there is no summary job to resume from; an opened `ready`
  meeting then gets the no-model chips instead.
- The pass is batch work: the app composes its voice extraction and model
  proposer as `SpeakerNamingWorkload.postCapture` (`.background` scheduler
  priority, `postCapture` workload class), and each of those steps first waits
  for the resource governor's admission, which holds post-capture work while a
  capture runs. A step still waiting when its budget ends is skipped as
  `deferred` when the governor is holding that step's workload kind (voice:
  `speakerDiarization`, model: `languageInference`), otherwise as timed out.
  A pass with a deferred step does not settle its marker: it counts a
  deferral and suspends the summary job until capture ends, when the worker
  resumes it. The third deferred
  pass for one diarization (`NameSpeakersBeforeSummary.maxDeferredPasses`)
  settles it with what it has, so the remaining voices stay chips. Suggest
  names and an opened meeting keep interactive priority.
- Applied names go through `applyAutomaticSpeakerName` (spec 05): the rename
  and its Undo record commit together, a name the user set first is refused,
  and a name declined anywhere in the meeting is skipped, even for a speaker
  re-diarization minted later. The owner's name is refused before the write.
  A second run applies nothing new.
- **`ResolveAutomaticSpeakerName`:** Keep removes the record. Undo clears the
  name, declines it and carries the summary text back from name to label in
  one transaction, so a crash never leaves the name in the summary with its
  Undo gone. An occurrence is left alone only inside a known longer name,
  another speaker's display name or a calendar invitee's full name in that
  meeting ("Ana María" keeps "María"); "Thanks María" or "Según María" is
  replaced. When the name is part of such a longer name and a summary
  exists, the sparing rewrite still runs atomically in the undo transaction
  (removing standalone occurrences while preserving the longer name, whole or
  shortened) and the summary is also queued again from the current cast at the
  summary lane's background priority, with the current summary's recipe,
  language and detail (`SummaryRegenerationQueueing`, outcome `regenerating`,
  spec 04), because the text may still use another spelling of the name. If
  queueing fails and no text changed, the outcome is `failed`. A speaker
  renamed since then is never cleared (`speakerChanged`) and its record is
  removed.
- **`SpeakerNameProposalPolicy`** checks stored rows against the current cast
  on every read: an applied row needs the same speaker, label and shown name; a
  suggestion needs the speaker still unnamed and the name not taken.

## Canonical people (Band 5A / D86)

- `Speaker` remains one meeting observation. Its optional `personID` links to
  one user-confirmed `Person`; labels, accepted display names, calendar
  attendees, and voice matches are never identity by themselves.
- After a user manually renames a non-user speaker or accepts a transcript,
  calendar, or voice suggestion, Meeting Detail shows a separate explicit
  Remember action. The evidence source is retained as alias provenance but
  cannot invoke persistence automatically.
- Exact normalized aliases are candidate lookup only. No candidate lets the
  explicit action create a person; one or more candidates open a chooser that
  also offers “Create a separate person.” Duplicate human names therefore stay
  representable rather than being silently merged.
- `Me` remains structural hardware/voiceprint identity and is excluded from
  this first other-participant person vertical. `VoiceGallery` remains an
  independent encrypted file with its existing explicit consent, deletion,
  and no-sync behavior; schema v8 does not bind it to `Person`.
- A confirmed speaker pill shows a local checkmark. `.portavoz` bundles keep
  the meeting-local display name but strip `personID`, so the receiving device
  does not inherit private identity claims.

## Evaluation — `DiarizationEvaluation` + `portavoz-cli der`

- `parseRTTM` + scoring with FluidAudio's `DiarizationDER`. **Units**: miss/falseAlarm/confusion arrive in SECONDS and `der` as a ratio → normalize by total reference speech.
- Measured: **AMI 7.6%** (miss 3.7 / FA 1.3 / conf 2.6, collar 0.25 s) — M3 criterion < 15% ✓.

## Durable post-capture execution (D42)

`DiarizationOperationFingerprint` is the exact versioned identity of one
post-capture attribution attempt. It length-prefixes and hashes the meeting and
transcript revision, sorted full segment identity (including original per-turn
language), pinned diarization model/revision, clustering threshold, finalized
system-audio health/hash/duration evidence, and enrolled voiceprint. Pending or
incomplete runnable audio evidence cannot produce a job identity; no system
asset and terminal missing/corrupt evidence are explicit stable states.

After launch recovery, `ApplicationKit.ProcessPostCaptureJobs` claims a matching
diarization job, keeps its lease alive, and checks the identity again. It asks
the app capability adapter to process only finalized system audio longer than
one second. Silent or absent remote audio produces no turns. Model
load/inference failure retains the released best-effort behavior and publishes
honest unattributed system segments; cancellation of runtime acquisition or
inference propagates and suspends the job instead of committing "no speakers",
and file diarization stops at the next window once its task is cancelled; a finalized audio path that has
disappeared is a durable retryable failure. `SpeakerAttributor` output,
homogeneous language, transcript revision increment, job success, and the exact
dependent summary enqueue share one StorageKit transaction. The application
workflow owns lease, dependency, retry, cancellation, and completion policy;
the adapter owns recording-path resolution, the encrypted voiceprint read,
pyannote loading, and inference. For normal capture,
`ApplicationKit.StopRecordingJobFactory` produces the first exact job and
`StopRecording` admits it atomically with captured content, using the same
recording-scoped voiceprint future that seeded live diarization (D48/D49/D104).
After that transaction and before the post-meeting action, the workflow awaits
`PostCaptureSpeakerNaming` (D694, above). Before `applyVoiceMatches`,
`NameSpeakersBeforeSummary` checks `VoiceMergeAdvisor.oneOnOneCollapsePlan`
(gated on `autoNameByVoiceEnabled()`, D706, and skipped whenever the user made
any speaker-domain correction on any transcript revision, not counting the ones
an earlier automatic merge wrote; voiceprints are
extracted only when a single calendar invitee or one voice's `>= 85%` speech
share opens a 1:1 path. A calendar that contradicts a 1:1 closes both paths:
a `guestCount` above one, overlapping bookings included, or a voice
already named someone else. So does a calendar read that fails or times out, which
the pass records as a calendar skip. A sole guest without a usable name leaves only
the acoustic path. The plan is dropped if the cast or transcript
revision changed during extraction) and folds
high-confidence fragmented 1:1 voices via reversible `MergeMeetingVoices`
corrections, recording originating-device-local `autoMergedVoice` provenance
(`v75`) so Meeting Detail surfaces `"Merged automatically · Separate"` on that
device (on peer devices that receive the synced `.changeSpeaker` correction, the
merge stays reversible via the speaker menu's `"Separate"` action). Either a merge or
a name applied before summary changes the summary's input fingerprint (computed
over the corrected transcript), so the enqueued summary job is cancelled with
`MeetingStore.summarySpeakersChangedCode` and re-admitted against the unified,
named cast. After a Refine, `ApplyRefinedMeeting` rereads the corrected
transcript once that pass ends, so the Apuntador refresh and the regenerated
summary carry the revision storage checks.

## Known limits

1. Formal DER for a real meeting pending (draft RTTM awaiting user correction in `~/Desktop/portavoz-verificacion/`).
2. Sortformer (better for fast dialogue, according to humla) not evaluated; Argmax's SpeakerKit (same package as WhisperKit) is an alternative to benchmark.
3. Attribution with long coalesced rows relies more on proportional distribution (acceptable, not measured separately).
