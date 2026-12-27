# Spec 01 — Audio capture (AudioCaptureKit)

Status: implemented and verified in real meetings (Jul 2026). Decisions: D5 (dual-channel), D6 (process taps), D24 (superseded AEC default), D27 (audio first-class), D36/D37 (durable reservation and provisional rollback), D38 (validated atomic publication), D40 (evidence-first launch recovery), D46 (staged external-audio ownership), D48/D49 (application-owned Stop/Start policy), D50 (validated launch reconciliation), D51 (validated bundle-attachment Saga), D52 (off-main bundle audio export), D70 (model-independent capture and durable transcript recovery), D91 (captured Apuntador evidence conservation), D104 (application-owned post-capture execution), D120 (system callback liveness and recovery), D123 (long-call finalization and content-free capture evidence), D125 (observational call-safe capture), D127 (audio-priority Stop and same-pass launch recovery), D162 (audio-first live-speech residency), D163 (generation-fenced route handoff), D168 (bounded persisted-level presentation), D173 (observational clipping evidence).

## Channel model (D5)

Two SEPARATE streams, never mixed before diarization:

| Channel | Source | Meaning | File |
|---|---|---|---|
| `microphone` | `MicrophoneSource` (AVAudioEngine) | The user's voice — "Me" by hardware ground truth | `Audio/<meeting-uuid>/microphone.caf` |
| `system` | `ProcessTapSource` (Core Audio process taps) | The other participants (audio from other apps) | `Audio/<meeting-uuid>/system.caf` |

`AudioChunk` (PortavozCore): `channel`, mono `samples: [Float]`, `sampleRate`, `timestamp` (exact channel CAF file position in seconds, anchored to the shared session `HostClock`), and `isPadding` (`true` for symbolic silence chunks expanded by `CaptureDeliveryBuffer`, `false` for captured audio).

## MicrophoneSource — `Sources/AudioCaptureKit/MicrophoneSource.swift`

The app's meeting composition resolves the preferred input; an unavailable
saved UID is not erased by the per-session fallback. That is an
application-level rule, not a change to the raw capture source, route-recovery
policy or audio callback scheduling.

- **Raw by default and for every production meeting (D125)**:
  `MicrophoneSource` defaults `voiceProcessing` to `false`, and the macOS
  recording composition passes `false` explicitly. The app has no AEC
  preference: stale `aecEnabled` defaults are ignored. This prevents
  AVAudioEngine from changing the shared output graph or enabling call-audio
  ducking. The CLI is raw by default and exposes `--aec` only as an explicit
  diagnostic opt-in; short local-voice enrollment remains the sole app workflow
  that may explicitly request voice processing.
- **`warmUp()`**: starts the selected raw input engine without a tap while the
  process tap and optional live models prepare. It yields no samples; the
  session clock still anchors at the first real tap callback. The warm-up
  validates that the hardware format has a finite positive sample rate and at
  least one channel before asking `AVAudioEngine` to prepare. An unavailable
  route is therefore a recoverable start failure rather than an Objective-C
  exception that terminates the process. Capture waits for an in-flight warm-up
  before installing its tap, and every warm-up, start, stop, and device-restart
  graph mutation is serialized on one queue.
- **Device-change resilience (D163, D725)**: observes `AVAudioEngineConfigurationChange` (connecting headphones silently stops and uninitializes the engine). The callback only submits a delayed request and returns from AVFAudio's internal queue. A pure generation gate coalesces burst notifications, bounds retries to 10 attempts (~5 s) before surfacing a terminal `.sourceFailed` channel failure, and invalidates pending work at Stop. The admitted handoff retires the old graph and creates a fresh `AVAudioEngine`, where exactly one noncoercing tap (`format: nil`) follows the settled hardware. Each tap/IOProc closure captures a monotonic delivery generation so stale retired callbacks cannot mutate timeline state. `MicrophoneSource` and `ProcessTapSource` share one session `HostClock` (created by `RecordingSession.start`), check `isHostTimeValid` / `.hostTimeValid` without synthesizing wall time, and reconcile gaps `> 20 ms` on initial channel alignment (`.initialOffset`), explicit graph rebuilds (`.routeChange`, `.processJoined`, `.globalSwitch`, `.recovery`), silent native-rate flips, and steady-state per-callback jumps (`> max(20 ms, 2 * nativeDuration)`), while keeping the `> 0.5 s` steady-state safety net. `CaptureDeliveryBuffer` records exact integer-frame discontinuities (capped at `1_024` with `discontinuitiesTruncated = true`), separates startup `.initialOffset` into `alignmentPaddingFrames`, and flags `requiresAttention` when any single mid-stream discontinuity exceeds `0.5 s` (`CaptureDiscontinuity.significantGapSeconds`) or the mid-stream discontinuities longer than `100 ms` (`CaptureChannelReport.cumulativeJitterFloorSeconds`) add up to more than `2.0 s` (`CaptureChannelReport.cumulativeMidStreamAttentionSeconds`), so sub-100 ms clock jitter never accumulates over a long call; a missing or truncated map falls back to `paddingFrames > 0.5 s`, and legacy `paddingFrames > 0` applies when `sampleRate == nil` (D726). This prevents both stale-format failures and cumulative sub-500 ms drift across Bluetooth HFP and per-app tap rebuilds.
- **Rate conversion carries its phase (D503)**: each source owns one
  `LinearResampler` under its delivery lock. Its capture-specific geometry
  wrapper delegates interpolation to the pure shared
  `PortavozCore.StreamingLinearResampler` (D548), which is also usable by
  off-callback analysis without making transcription depend on capture. It keeps the fractional read
  position and the last sample between callbacks, so a device running at a
  different rate than the stream cannot lose the per-buffer remainder and
  drift away from the system channel. The unused single-shot `Resample.linear`
  and its duplicate characterization tests were removed; capture uses only the
  streaming converter.
- **PCM discontinuities are not notification-dependent (D510)**: the converter
  remembers the validated source/target rate pair of nonempty PCM and retires
  its phase and carry when either changes. Both sources send same-rate buffers
  through that path too: passthrough must end an earlier conversion interval.
  Empty or rejected buffers do not replace an active pair. Explicit graph
  resets still handle two different devices reporting the same rate.
  `MicrophoneSource.makeInputTap` builds the exact native callback independently
  of graph installation; synthetic native-buffer tests exercise profile flips,
  passthrough intervals, one-frame chunks and delivery without starting hardware.
- Device selection by UID/name (`--mic` in CLI) through `kAudioOutputUnitProperty_CurrentDevice`; on restart, if the pinned device has disappeared, it falls back to the default. The app preserves the preferred UID, marks it unavailable in Settings, and uses the default input only for that recording.
- **Local mute**: `setMuted` replaces every mic-channel buffer with exactly the same number of zero samples. It also discards the resampler's previous voice sample, without resetting its phase or output count. Otherwise the first muted interpolation still contains prior voice. The call is untouched and the dual timeline remains aligned; unmute cannot recover input captured while muted.

## ProcessTapSource — `Sources/AudioCaptureKit/ProcessTapSource.swift`

- `CATapDescription(stereoMixdownOfProcesses:)` receives `[AudioObjectID]` directly (not `[NSNumber]`); PID→object through `kAudioHardwarePropertyTranslatePIDToProcessObject`. No PIDs = global system tap.
- Requires a private aggregate device with `kAudioAggregateDeviceTapListKey` + `kAudioSubTapDriftCompensationKey: true`; the format is read with `kAudioTapPropertyFormat` BEFORE the IOProc.
- **A tap without TCC permission delivers SILENCE, not an error** (0.0 peak in `system.caf` = missing "Grabación de pantalla y audio del sistema" → enable and relaunch). `RecordingSession.Summary.peaks` detects it.
- **OUTPUT-change resilience (D163)** (real field bug Jul 2026: switching from Mac speaker → headphones left the system channel muted): the tap/aggregate binds to the default output when created and does not follow it automatically. `ProcessTapSource` listens to `kAudioHardwarePropertyDefaultOutputDevice` and **rebuilds the graph** (tap+aggregate+IOProc) on the new output while preserving the same stream/continuation; it resamples to the original rate and fills the switching gap with silence. Start, listener registration, every admitted rebuild/retry, callback recovery, and Stop now mutate Core Audio identifiers only on one rebuild queue. The same generation gate coalesces bursts and prevents a queued rebuild from racing or undoing Stop. Real Core Audio continuity still requires the explicit field gate in `GAPS.md`.
- **Callback-death recovery (D120/D123/D725)**: `RecordingSession` monitors callback liveness symmetrically across `.system` and `.microphone`: after a channel has delivered its first frame, persisted frames from its peer act as a heartbeat. Eight seconds without another frame emits content-free stalled/retrying health, asks the channel's `RecoverableAudioCaptureSource` (`ProcessTapSource` or `MicrophoneSource`) to rebuild its graph in place, and retries no more than every eight seconds. A returning frame emits recovered health. If a started channel has delivered zero frames for `stallAfter` (`8 s`) while its peer is active, `SystemCaptureLivenessPolicy` emits one observational `.neverStarted` event without requesting a rebuild or changing the HUD state. Silent PCM is healthy liveness and never triggers a rebuild; a channel that already failed permanently is retired from liveness tracking. After two continuous remote outage minutes, the full view and HUD make Stop prominent because the call may have ended, but recovery continues and the outage itself never stops the recording.
- **Per-app tap isolation**: when `ProcessTapSource` is initialized with explicit meeting-app `processIDs`, resolving zero audio process objects fails closed with `AudioCaptureError.targetProcessesUnavailable` rather than silently widening into a global Mac tap; rebuild retries remain bounded to 10 attempts (~5 s) before terminating the channel cleanly.
- **Call-ended stop (D604)**: `CallEndDetector` (PortavozCore) watches the persisted level of both channels in captured time. Once the system channel has carried at least 10 s of sound, three minutes with both channels quiet (2 s smoothed RMS under about -50 dBFS on the system side and -40 dBFS on the microphone) ask "Did the call end?" in the recording view, the HUD and, when notifications are already allowed, a macOS notification with Stop recording / Keep recording. Without an answer the recording stops through the normal Stop path five minutes later. Remote or nearby speech cancels the question; Keep recording silences it until the remote side is heard again. A recording without remote sound never asks. The pure policies and full session-to-source recovery are unit tested; a real Core Audio recovery remains a field gate.
- **App-mode scope**: `captureMode` (`auto`/`app`/`system`) decides between global and direct taps. At Start, the direct tap includes the PID of each running meeting-first app or recognized browser (Chrome, Safari, Arc, Dia, Edge, Brave, Firefox, Vivaldi, Opera, Comet), plus each messaging-first app (WhatsApp, Signal, Telegram, Loom…) only when it is already using the microphone at Start, and the helper processes of those apps, idle ones included (a dot-delimited child or a delimited `-helper`/`_helper` suffix, as specified in spec 06); music, notifications and chat sounds outside a call are excluded. When nothing qualifies, the global fallback tap excludes those chat apps' processes. Without a recognized app, an empty list explicitly degrades to the global tap, as explained in Settings.
- **Processes that join later**: an app open at Start may reach Core Audio only when its call begins, browsers start audio helpers on demand, and a user may open a meeting app or answer a browser/chat call after Start. `ProcessTapSource` asks its discovery closure for current catalog processes when `kAudioHardwarePropertyProcessObjectList` changes and every 3 s (`MeetingAppDetector.LiveTapTracker` applies `midRecordingTapUpdate` and reports live app-name additions through `StartRecordingSession.setTappedMeetingAppsHandler`). Already-tapped apps stay sticky; newly appearing meeting-first apps join immediately on an exact catalog bundle ID or active helper audio; late browsers and messaging-first apps join only once a process uses the microphone, then stay sticky with all helpers. `ProcessTapSource` compares Core Audio objects (not PIDs) with the live tap and rebuilds once per new object through the serialized rebuild queue with a `0.5 s` process-join settle window (`AudioRouteTransitionTiming.processJoinSettleDelay`) that coalesces rapid helper bursts while yielding to higher-priority rebuilds (`.recovery` > `.globalSwitch` > `.routeChange` > `.processJoined`) without resetting their retry budget. Each pass replaces the captured set, so a PID macOS reuses is never tapped; an empty pass keeps the previous set, because an empty set means a global tap. `CaptureChannelReport.addedProcessIDs` lists the processes that joined; it stays out of the sync evidence comparison (`hasSameEvidence(as:)`), since an older peer drops it.
- **Switch to global**: the silence notice offers **Capture all system audio** when a per-app tap has carried no remote sound, or none for 60 s after it did (`suggestsGlobalCapture`). `switchToGlobalCapture(excluding:)` snapshots the apps already admitted in `LiveTapTracker`, stops tracker notifications, and rebuilds the same stream as a global tap without Portavoz and without chat apps that are neither using the microphone nor already admitted during this recording. There is no way back to the per-app tap in that recording.
- Core Audio process taps do not introduce a constant ~2.4 s startup latency (that figure was a historical ScreenCaptureKit artifact). Field measurements across 40 recordings show `<= 110 ms` total mic-vs-system duration delta in 34/40 meetings; any startup skew `> 20 ms` (including late first tap callbacks when a meeting app starts audio later) is aligned against the shared session `HostClock`, anchored at `RecordingSession.start` before any source starts, and recorded as an `.initialOffset` discontinuity in `alignmentPaddingFrames` (D725).

## RecordingSession — `Sources/AudioCaptureKit/RecordingSession.swift`

Actor that coordinates sources and writers by channel (created lazily with the first chunk, at the source's actual rate). `onChunk` is the seam where live transcription attaches without making the writer wait. `onHealthEvent` carries content-free stalled/retry/recovered/stream-failed evidence to the application boundary. The liveness policy itself is behind a short lock rather than an actor hop for every chunk; only a rare signal re-enters the actor for source lookup and recovery. A failed channel ends its file and does NOT kill the session (per-channel errors in the Summary). `Summary`: published files, `PublishedCaptureFile` evidence, seconds written, peak/RMS amplitudes, errors, and `driftSeconds`.

`Summary.framesWritten` retains the exact integer PCM count for every created
writer; seconds are a projection, not the conservation authority. Stop waits
for both consumers, snapshots the counts, explicitly closes each native writer,
and only then sends staging URLs to publication. This makes the publication
boundary independent of when completed Swift task contexts release captures.

### Checked PCM geometry and failed-source ownership (D478)

`CapturePCMGeometry` admits finite positive rates, exact native frame counts,
finite resampling ratios, and overflow-checked clock-gap/delivered totals before
numeric conversion or PCM allocation. The microphone and process tap share this
policy; tap ASBD admission also requires a positive channel count. Invalid
geometry finishes the affected stream with `unsupportedFormat`, not a numeric
trap or silent passthrough. Normal interpolation, pinned stream rate, the
half-second gap threshold, and exact padding timestamps/frame totals remain
unchanged. The writer rejects an invalid rate before native format creation and
checks native capacity plus accumulated frame count before each durable append.

A consumer failure reports the existing per-channel health/error evidence, then
retires only its UUID-owned source outside the realtime callback. Global Stop
claims all remaining source owners before its first suspension, so a producer
that fails during teardown is not stopped twice. The healthy peer continues;
accepted staging audio remains available for the existing Stop/publication path.
This owner fence does not authorize overlapping application recording lifecycles.

Numeric representability is not a physical-memory budget. D482 adds separate
physical allocation/backlog admission below. Hardware route recovery and
physical Sequoia/Tahoe validation remain separate from arithmetic tests.

### Native PCM views and interleaved channels (D479)

`Downmix` owns one Float32 PCM admission path for both `AVAudioPCMBuffer` and
raw Core Audio buffer lists. Before borrowing samples, it verifies linear PCM,
native endianness, 32-bit samples, finite positive rate, exact frame stride,
channel/buffer layout, whole frames, matching planar byte counts, and alignment
for available nonempty data. Coherent empty buffers remain empty.
The platform still owns the native pointers' validity and lifetime; declared
metadata checks cannot validate an arbitrary forged allocation.

Both views then use the declared interleaving. Planar averages retain the
released channel-sum/multiply order; interleaved averages advance by the complete
frame stride rather than confusing adjacent channel values with later frames.
A short later plane is an unsupported-format error, never a truncated channel.
Core Audio explicitly allows disabled input to retain nonzero byte counts with
null data: that state is typed internal unavailability. Capture skips the whole
incomplete chunk before clock anchoring, retaining stream/liveness/route recovery
rather than inventing a silent channel or permanently stopping disabled input.
Other malformed layouts use the existing per-channel failure/owner-retirement
path. External-file silence inspection
keeps the channel when downmix admission fails, matching its unreadable-file
policy rather than declaring uninspected audio silent.

This closes native-view safety and channel-mixing defects. D482 separately
bounds capture backlog and long-gap allocation; full resource qualification
remains distinct from those structural guarantees.

### Persisted level evidence (D168)

After `CaptureFileWriter.append` accepts a chunk, `RecordingSession` performs
one PCM scan that both accumulates final peak/RMS media evidence and derives a
compact per-chunk `PersistedAudioLevel`. The optional `onLevel` callback
receives channel, clamped peak, RMS, timestamp, and exact accepted chunk
duration only after that durable append. The application can therefore drive
meters, silence warnings, and sustained-ceiling evidence without rescanning or
retaining the full sample array. Its clipping policy accumulates captured time,
not callback count, so a route with different buffer sizes cannot change the
warning threshold. This evidence is observational: Portavoz neither attenuates
the source nor changes the call graph or raw recording. `onChunk` remains the
independent live-consumer seam; neither callback can delay the writer with an
actor hop or model operation.

Startup is transactional at both levels. `ApplicationKit.StartRecording`
samples title/language/vocabulary/capture preferences once, asks a private app
runtime to resolve microphone authorization before any `AVAudioEngine` access,
warm the microphone, select structural channels, and report whether a verified
live Parakeet instance is already resident. A user-initiated Start may issue
the one-time macOS prompt; denied or restricted access fails through the typed
preparation boundary without constructing an input graph. Model readiness is
evidence, never a capture gate. Before any source starts, the use case
atomically inserts a `recording` meeting shell and one pending `AudioAsset`
reservation per selected channel. The runtime then starts `RecordingSession`
immediately. If Parakeet is resident, preparation claims one active-use lease
and the recording-scoped attacher owns it across one direct stream per channel;
otherwise the attacher joins one deduplicated verified model load after audio
is active and takes the resulting lease only for that recording. Stop never
waits for a cold process load: a late completion ends its lease without
attaching, while the session remains marked for complete transcript recovery.
A failed live lane sets the same recovery marker without stopping audio or its
peer. Source-start failure stops partially started sources, closes any live
feeds, stops mic warm-up, and ends any claimed runtime lease. The use case
inspects both reserved
staging paths and their published counterparts: any file retains the shell as
`needsAttention`; only an untouched empty shell can pass D37's guarded discard.
Every failed attempt schedules idle engine release (D49).
Start exposes only `StartRecordingFailure` codes/categories across the
ApplicationKit boundary. Preparation, reservation, capture, preserved-recovery,
and failed-recovery cases retain their distinct durable outcomes; dependency
messages and paths remain inside adapters, while the macOS app localizes retry,
Library, or diagnostics recovery (D77).

The successful runtime returns an opaque `StartRecordingSession` that owns the
concrete microphone, process tap, `RecordingSession`, live feeds, and one
voiceprint future. `RecordingController` owns the live UI callbacks, streaming
diarization, and rolling summary without importing concrete capture state.
Local mic mute crosses the opaque session synchronously so it affects the next
buffer before a following Stop can overtake it.

Each reservation and writer uses `<channel>.partial.caf`. On stop, all writers
are released, each non-empty mono CAF is reopened for validation, SHA-256 is
streamed in 1 MiB chunks, and actual sample rate/channel count/duration/size,
finite peak/RMS dBFS from successfully written, signed-PCM-clamped samples, and
`healthy`/`silent`/`clipped` health are captured.
`CaptureFilePublisher` refuses cross-directory publication and existing final
paths, then one same-directory rename publishes `<channel>.caf`. Missing
channels stay metadata-free; a staging file that could not publish remains for
recovery. Header inspection, file-size evidence, streamed SHA-256, and
publication run sequentially on a dedicated serial utility `DispatchQueue`
after every writer handle closes. Stop still awaits exact durable evidence, but
multi-hour blocking file IO does not occupy Swift's cooperative executor, and
one channel's failure does not block a healthy peer.

At process launch, `ApplicationKit.RecoverInterruptedMeetings` requests pending
asset evidence through a private macOS adapter. That adapter scans both the
configured recordings root and the default fallback. Staging-only CAFs are
reopened, remeasured from persisted PCM, hashed, classified, and published;
final-only CAFs receive the same full validation. File inspection runs off the
main actor because meeting-length hashing and signal measurement must not block
launch. Missing files remain explicit missing evidence. Staging plus final, or
duplicate candidates across roots, is `capture.recovery.ambiguous`: every copy
is preserved and Portavoz neither overwrites nor guesses (D40/D50).
If a stale `recording` shell already contains transcript or other recovered
children, the use case first marks it with canonical
`capture.publication.failed`, then installs only the validated asset evidence in
the same launch pass. StorageKit derives `ready` when that existing transcript
and the complete published assets satisfy the aggregate invariant; a second
restart is not part of the recovery protocol (D127). A `needsAttention`
`capture.*` meeting that already holds transcript segments and no pending
asset skips capture-shell recovery and goes to lifecycle reconciliation, so
launch no longer re-labels it or forces a Library refresh every time.

`ApplicationKit.StopRecording` installs `captured`, finalized/missing assets,
provisional live cast/transcript, notes, Apuntador cards with optional
role-separated transcript evidence, and the exact first
job in one StorageKit Unit of Work before derived work. A complete first-pass
`transcription` job is admitted when captions are empty or any live lane was
unavailable/failed; otherwise the initial job remains `diarization`. The
transcription worker joins verified Parakeet preparation, transcribes each
healthy finalized channel in its real channel role, applies mic-noise and bleed
hygiene, atomically replaces the complete transcript/cast, advances its
revision, and enqueues exact diarization. Truly silent audio cannot admit that
job and remains visible as `needsAttention` with explicit empty-transcript
guidance. The worker records `processing` and finally `ready`; batch attribution
atomically replaces the provisional cast. A later required-write failure
preserves the meeting as `needsAttention`. Stop schedules
engine release on every accepted outcome, even when there was not enough audio
to keep. The handoff compares reservation timestamps through GRDB's canonical
millisecond representation rather than raw in-memory `Date` equality, so an
ordinary `Date()` reservation cannot be rejected only because SQLite discarded
submillisecond precision.
Stop applies the same D77 boundary with distinct local-state, invalid-input,
snapshot-persistence, recovery-persistence, and destructive-cleanup failures.
Its result still carries a committed fallback when one exists, so typed errors
cannot misrepresent preserved audio or a successful recovery write.
Snapshot rejection first receives one exact retry so a transient persistence
failure keeps every released payload. A repeated rejection enters D127's
bounded ladder: core transcript/cast/notes plus valid Companion provenance;
then finalized audio/notes plus complete durable transcription; finally the
strongest canonical `capture.*` needs-attention projection. Generated Companion
cards without their successful run are omitted rather than persisted with
invented provenance. Every accepted rung remains atomic, discoverable, and
recoverable.

`CaptureFileWriter`: 16-bit mono PCM through AVAudioFile from Float32, **CAF** container — its data chunk remains sized "to EOF" while being written, so a crash leaves the file readable. One grow-only PCM buffer is reused for every callback and explicitly closed at Stop; variable-size chunks can grow the buffer but meeting duration cannot. Publication's 1 MiB SHA-256 loop drains every `FileHandle` block in its own autorelease pool, so finalizing a multi-hour file cannot retain one `Data` per block. **Empirically verified (Jul 2026)**: `kill -9` at 6 s of recording → WAV read 0.00 s / 0 bytes; CAF preserves 5.23 s. Readers continue through `MeetingAudioLayout.channelFile`, which prefers user-compressed `.m4a`, then current `.caf`, then legacy `.wav`; staging files remain invisible. `verify_drift.mjs` converts CAF with afconvert.

## Verified synchronization (M1)

- **Measured drift: 4 ms over 22 real minutes** (+4 ppm, linear across 5 points; 30 min projection ≈ 7 ms; criterion < 50 ms). Harness: `scripts/verify_drift.mjs` (RMS envelope correlation, ±5 s range with edge warning — with ±2 s, the actual 2.4 s offset fell outside the range and reported false drift).
- Method requirement: both channels must share real audio (meeting over speakers, or a real call where the mic captures the user).
- **Accelerated long-capture proof (D191):** `make long-capture-baseline`
  drives 172,800,000 frames per channel (three logical hours at 16 kHz) through
  `RecordingSession`, with at most one unacknowledged chunk per channel. The
  Release report requires exact writer and published-file frame counts, healthy
  media, zero frame drift, and a 16 MiB duration-invariant heap fence. It is not
  real-time route, thermal, disk-pressure, or physical-footprint evidence.

## Recordings folder

`RecordingsLocation` (StorageKit, spec 05): configurable root with a marker file shared by app/CLI, fallback resolution, and resumable migration.

Settings enumerates microphones through `ApplicationKit.LoadAudioInputOptions`.
The workflow exposes only stable UIDs and display names; the private macOS app
adapter maps `AudioDeviceCatalog` results off the main actor. SwiftUI keeps the
system-default choice and the selected UID, but it does not import Core Audio
capture types or enumerate devices directly.

## Known limitations and risks

1. **Call coexistence after removing VPIO (D125)**: the unsafe taps + VPIO
   combination is no longer part of meeting capture. A real-call
   A/B on Sequoia and Tahoe must still prove that starting Portavoz leaves
   participant playback and the meeting app's uplink unchanged while both
   Portavoz channels continue advancing.
   - **Field finding (21 Jul 2026): system callbacks can stop while the mic continues.** One real recording's system staging file stopped advancing after 33:20 while the microphone continued for more than two hours. D120 now detects that shape, warns without interrupting the mic, and rebuilds/retries the tap. Still pending: reproduce callback death and verify that a returning IOProc clears the warning and resumes the same timeline.
   - **Corrected field finding (23 Jul 2026): microphone distance was not the
     complete explanation.** One earlier trace improved from ≤ −45 dBFS on the
     built-in mic to −15…−25 dBFS after switching to AirPods, so hardware
     distance remains a useful warning signal. Later Sequoia and Tahoe calls
     reproduced participant ducking and a muted/extremely quiet conferencing
     uplink exactly when Portavoz started with VPIO enabled. D125 removes that
     shared-graph mutation. The live low-mic meter remains useful, but it must
     not be used to dismiss call-coexistence failures.
2. ~~Crash safety~~ — **RESOLVED**: CAF container verified against kill -9 (above).
3. **No "room" channel** yet (iPhone as a room mic through Continuity — planned, PRODUCT).
4. PCM = ~126 MB per channel per 22 min (CAF, same bitrate as WAV); **speech-tuned AAC transcode (M11/D112/D729)** through the ApplicationKit "Compress audio" workflow (`AudioTranscoder` in `AudioPlaybackKit`). Encodes mono channels at the highest Core Audio–supported AAC-LC bitrate `<= 64 kbps` (stereo imports preserved `<= 96 kbps`, wider lossless imports mixed explicitly to stereo first (even channels left, odd right, each side averaged, so no channel is dropped), sample rates clamped to `<= 48 kHz` in the PCM reader, verified with `AVAssetWriter.canApply(outputSettings:forMediaType:)` before writer input creation). Each channel encodes to a unique hidden staging file (`.<channel>.<uuid>.partial.m4a`, distinct from capture `<channel>.partial.caf`), verifies readability and duration within `0.5 s`, flushes with `F_FULLFSYNC`, re-checks settled admission (anti-TOCTOU), publishes atomically via `renamex_np(..., RENAME_EXCL)` (where the volume lacks it, such as exFAT, an `O_EXCL` placeholder plus `rename`; for that brief window the empty `<channel>.m4a` exists, and `MeetingAudioLayout` skips an empty `.m4a` so readers keep the lossless channel) plus parent-directory `fsync`, records derived `.compressed` `audioAsset` rows, and deletes lossless originals only after publication and metadata persistence succeed. Idempotent directory reconciliation recovers interrupted channel batches when Meeting Detail prepares playback and before each compression (a lossless sibling is removed only when the `.m4a` matches its `.compressed` row's SHA-256, or, with no row, the original's duration; a readable `.m4a` that no longer matches its row keeps both files; an unreadable `.m4a` beside a readable original is rolled back; abandoned staging is cleaned). Tail trim settles leftovers before the cut and refreshes `.compressed` rows after it. The open-time pass does nothing, without hashing or writes, unless staging or a lossless sibling of an `.m4a` exists. Compression, reconciliation, tail trim and Refine's stored-audio read hold an in-process per-folder `MeetingAudioDirectoryLock` (cancellable waits; Refine loads models before taking it); the open-time pass skips a busy folder.

## Durable post-capture handoff (D43)

`RecordingController.stop` flushes the concrete `RecordingSession`, finishes
live consumers/diarization feeds, and maps finalized publication evidence into
an immutable `ApplicationKit.StopRecording` request. A recording-scoped
voiceprint read begins while capture is active. The use case reconciles
finalized or missing assets, derives provisional cast and homogeneous aggregate
language without translating per-turn text, and installs assets, transcript,
notes, retained Apuntador cards and their question/answer evidence, their successful generation-run links,
completed failed/cancelled Apuntador attempts, and the exact first diarization
job in one StorageKit transaction. Unlinked legacy/bundle-style cards remain
valid. It then kicks the process supervisor; the controller navigates
immediately from the typed success. Relaunch resumes the same owner-leased work
after capture recovery through `ApplicationKit.ProcessPostCaptureJobs`. That
workflow owns lease heartbeats, exact fingerprints, dependent-job admission,
retry/cancellation policy, terminal action timing, and engine-release timing;
the app retains concrete files, models, preferences, Shortcut, and process
supervision. Job-admission failure cannot expose a half-installed captured
snapshot. D127 first repeats the exact snapshot once, then conserves core live
content before falling back to finalized audio plus durable transcription and,
only if needed, an explicit canonical `needsAttention` projection. No rung
deletes audio or downgrades generated provenance. Empty publication evidence
preserves staging/final recovery files or discards only an untouched empty
shell (D48/D66).

## External-audio ownership (D46)

External import is separate from live capture but follows the same
audio-first ownership rule. `ApplicationKit.ImportMeeting` asks an app-owned
filesystem adapter to copy the source as the system channel on a
utility-priority task. That copied directory is staged ownership: it does not
become a library asset until StorageKit atomically commits the meeting, cast,
and transcript. Any required preparation, transcription, or aggregate-write
failure before that commit attempts to remove the staged directory without
masking the original error. Once the aggregate commits, optional diarization
or summary failure never removes its audio.

`.portavoz` attachment import is a separate D51 application workflow. Its
private format adapter validates the decoded handoff down to at most one
`system` and one `microphone` attachment with an m4a/caf/wav extension. The
filesystem adapter constructs only canonical filenames under the freshly
remapped meeting directory, cleans a partially written directory, and treats
the completed directory as staged until the full relational bundle aggregate
commits. A later Store failure triggers best-effort compensation without
masking the persistence error.

`.portavoz` attachment export is the symmetric D52 application workflow. A
private filesystem adapter resolves the configured recordings root with the
existing default-root fallback, checks channels in canonical system then
microphone order, and uses `MeetingAudioLayout`'s m4a/caf/wav preference.
Missing or unreadable individual channels remain degradable. Complete file
reads run on a detached utility task before the external format adapter encodes
the bundle; no meeting-length audio is loaded from SwiftUI.

## Planned (not implemented)

Other planned work: room channel; −23 LUFS normalization in the capture
pipeline (today only peak-normalize before Whisper, spec 02).
Playback/waveform/clips, skip silence, AAC transcode, and import are already
implemented in M11 (spec 06 + AudioPlaybackKit).

### Bounded pull delivery and independent failure evidence (D482, D726)

`CaptureDeliveryBuffer` retains at most 1,048,576 mono Float frames (4 MiB) and
4,096 fixed ring slots (~256 KiB descriptor ring) per producer. Descriptor
capacity is sized so `packets * 256 >= frames`, keeping the 4 MiB frame budget
as the governing limit for Core Audio IO callbacks of 256 frames or more
(including default 512-frame process-tap callbacks and low-latency clients)
while still preventing tiny callbacks from creating unbounded metadata. Both
downmix input and resampling output counts are admitted before allocation;
`finish` logs content-free `highWater` (`peakFrames`, `peakPackets`) telemetry
off the real-time audio thread for active channels. This is a starting engineering budget (~21.8 s at 48 kHz),
not an SLA for slow disks. Native buffers, callback scratch arrays and one
in-flight pull are outside the retained-queue count and must be included in
process-level resource measurements.

Packets carry padding counts/timestamps instead of silence arrays. One
`AsyncThrowingStream(unfolding:)` pulls chunks of at most 4096 frames; it has no
second push queue. Stop closes admission and drains accepted packets, including
padding. Overflow rejects the triggering callback, publishes a one-shot
content-free health notification and dispatches graph teardown off IO before
waiting for drain. Accepted/rejected-at-admission counts do not estimate future
uncaptured time. Cancellation wakes a parked consumer; concurrent consumer
misuse fails rather than replacing its continuation. The producer is single-use,
as are its existing clock and delivered-frame timeline.

`CaptureReportingSource` is optional: third-party/test sources remain valid,
with unknown producer counts. The session combines source evidence, successful
writer counts and publication failures in `CaptureReport`; a writer failure
makes its write count unknown because native partial writes cannot be proven.
The existing summary successful-append counter is retained for diagnostics.
A structurally inconsistent report degrades to explicit failure, not legacy
nil evidence. Long gaps are memory bounded but still require proportional CAF
writes and Stop time. Real disk pressure, hardware routes, and multi-hour
resource evidence remain open.

The unfolding closure owns a consumer lifetime token. Swift may discard that
closure on cancellation before its first invocation, so token release also
retires producer admission. RecordingSession checks cancellation after its loop
rather than treating a cancellation-induced nil as successful completion.
