# GAPS — Gap analysis for world-class quality

What Portavoz lacks compared with the state of the art measured in the two rounds of competitive analysis (PRODUCT.md). Ordered by impact. Each gap states **what exists today**, **what is missing**, and **where it is planned** — if it is not planned, it says so.

This is the canonical active backlog. Open and partial gaps state their remaining scope and acceptance evidence here; linked issues hold bounded experiments, not a second feature list. Implemented contracts belong in [ARCHITECTURE.md](ARCHITECTURE.md), [DECISIONS.md](DECISIONS.md) and the as-built [specs/](specs/README.md). Fully completed entries may leave this active list; git retains their history and stable gap IDs are never renumbered. **Pending field verification** below remains active work even when its implementation is complete. Deferred iOS design lives in [IOS.md](IOS.md); its delivery status belongs here.

## Code delivery and deferred external verification

The 1.0.0 code-ready delivery keeps automated functionality, compatibility,
architecture, performance, memory/recovery and English XCUITest validation in
scope. User-dependent approvals, permissions, external accounts, physical
Tahoe hardware, assistive interaction, real-field evidence and production
CloudKit verification are follow-up work rather than blockers of this code
milestone. They remain unverified, not waived into a passing claim. The physical
protocols and full-certification scorecard preserve those missing results.
Code readiness does not authorize publication or establish notarization,
production sync reliability, universal hardware support or real-world quality.

### Durable processing cancellation qualification

A genuinely cancelled Swift task cannot persist `suspendProcessingJob` through
GRDB's cancellation-aware write: the job retains its running lease and claim
attempt. An independent cleanup task whose handle is retained and awaited can
persist suspension, while the real owner fence still rejects cleanup after
another worker takes over. This is a latent workflow cleanup boundary, not a
confirmed reachable product failure: the post-capture supervisor never
cancels its private drain task (the audio-import owner does, and retires its
lease from a detached task), and a provider throwing `CancellationError`
does not itself cancel the caller. The existing workflow fixture covers that
thrown-error case. Real task cancellation of the complete use case, cancelled
generation provenance, and supervisor wake rescheduling remain unverified;
retained work must also be distinguished from delayed lease-based recovery.

### Recording migration safety

The implementation now rejects divergent or unverifiable same-name destinations,
compares complete trees and regular-file bytes before adopting an existing copy, and owns
movement plus marker publication in one compensating operation. Pre-existing duplicates
retain both sources even after commit; marker reset errors propagate. Native regressions
cover collision shapes, custom-root marker failure, actual failed marker writes,
reset, partial rollback and optional cross-volume rollback.

Native strict compilation and XCTest execution remain required evidence; portable
tooling tests do not qualify these filesystem guarantees. Abrupt termination,
physical volume loss, filesystem permissions and concurrent external writers need
separate host qualification. A caught-error rollback can itself fail, in which
case the existing stranded-recordings error must retain its recovery location.
Owned staging adds temporary disk-space/I/O cost on same-volume moves. Retained
pre-existing duplicates and hidden superseded recovery copies intentionally need
manual reconciliation; automatic cleanup requires stronger ownership evidence.
Two termination shapes remain unrecovered: a process exit after publishing a
destination but during source removal leaves a partial origin beside a complete
destination, and every retry to that folder fails closed as a conflict until the
copies are reconciled by hand; an exit during staging leaves a uniquely named
hidden `.partial-` copy that later runs never reuse or remove. Finder metadata
written into only one copy of an otherwise identical recording also counts as a
conflict. A resumable reconcile step needs its own ownership design and tests.

### Silent-tail audio mutation ownership

Trimming stages verified channel copies, rechecks lifecycle and active jobs in
its transcript write, and preserves an original backup when caught-error
restoration fails. The staging/job interleaving is covered by deterministic
store and use-case regressions. The database write and subsequent file swap
remain separate operations: there is no exclusive reservation preventing new
processing admission in between them. Cross-boundary ownership and abrupt
termination during the multi-file swap remain unqualified; retained recovery
backups require manual reconciliation rather than automatic deletion.

### Meeting merges stop where audio custody is unknown

Audio does not sync, and nothing in the synced meeting says that a recording
exists elsewhere. A merge therefore refuses any meeting with no audio folder and
no audio asset row on this Mac (D736). It also refuses meetings that could merge
safely: text-only bundles, meetings whose audio retention removed on the Mac that
recorded them, when merged from another Mac, and older meetings whose audio was
removed before asset rows existed. Possible follow-up: an optional synced field
that states which device holds the audio, or that nobody does. It needs a sync
contract change and a rule for peers that omit it.

A merge also waits for the transcript and voices of both parts. A transcription
that found no speech before failures recorded that reason has to be retried once,
and a recovered recording whose audio is not silent needs **Improve** first.

The later meeting's own recording follows Recently Deleted: automatic emptying
removes it after 30 days without checking that the merged copy is readable, as it
does for any deleted meeting. The earlier meeting's folder is checked. A check
here needs a stored link from the later meeting to the merged one.

### Synced meetings cannot be merged

A merge refuses any meeting that is or may be synced, and every meeting while
iCloud sync is on (D736). An upload that an older version sent and never saw
confirmed leaves no trace once **Remove this device** clears the transport state,
so such a meeting can still merge. Three reviews of an implementation that
rebased the other Mac's copy during replay found what a new design has to solve:

- A peer that predates the older-evidence rule refuses a meeting whose summary
  cites an earlier transcript revision, which every merge of a summarized part has.
- Rebasing dropped summaries and claim feedback written on the other Mac.
- Edits and notes made on the later meeting on another Mac never reach the merge,
  because only the merging Mac knows which copies replaced its lines. Radar items
  confirmed there stay with the deleted meeting for the same reason.
- A correction conflict applied half of the merge, could block uploads from the
  merging Mac, and was not cleared by undoing the correction. No screen resolves
  a conflict between two transcript revisions.
- Corrections were retired without a conflict when the merge had already settled.
- Titles have no date, so taking the other copy's title could revert a rename.
- Notes deleted on one Mac came back from the other copy.
- A merged meeting deleted on one Mac could be restored by a late copy.
- An exclusion chosen before the merge could turn off the one the merge set.

The Spotlight and Siri exclusion still travels only with a meeting's first sync.
Syncing later changes needs the date of each choice, a rule for a slow clock and
for versions that omit the date, and a system search rebuild when the change
arrives from another Mac.

### Refused incoming meetings are not retried

When applying a fetched meeting fails, the sync delegate records a failure and
moves on, and the engine state saved afterwards no longer offers that record.
Retry re-admits outgoing transfers only. A meeting refused by an older build,
such as one trimmed before the receiving Mac accepted older evidence, therefore
does not arrive just because that Mac updates.

To recover, update the receiving Mac, then change the meeting on the source Mac,
for example its title, so it is sent again. Alternatively, remove the receiving
Mac from sync and turn sync on again, which fetches the records in iCloud from
the start. Wait for the meeting to arrive before choosing **Include existing
library** there: that marks this Mac's older copy as pending, and a pending
local copy is kept over the incoming one. Neither route has been exercised
against real iCloud.

### Synced evidence whose segment was removed

A tail trim that removes a segment cited by a summary leaves that citation in
the exported aggregate without its segment. The receiving Mac refuses the whole
meeting as partial or foreign evidence. Refine and re-transcription tombstone
segments the same way while keeping earlier summaries, but that path has not
been reproduced. On the Mac that trimmed, a speaker rename also cannot rewrite
that summary, and undoing an automatic name fails. A fix has to decide how the aggregate represents unavailable
evidence.

### Device-local action review across meeting sync

Aggregate replay previously cascaded local dismiss/defer decisions away while
replacing action-item parents. The preservation implementation snapshots those
records and restores only surviving validated immutable summary/action identities,
without widening transport. Native replay regressions for dismissal, deferral,
cleared feedback, removed sources and confirmation still require execution before
this item closes.

### Meeting Detail compression permission delivery

Compression admission uses an indexed exact directory-owner query and retains
generation, session and directory fences. Its permission refresh is still
awaited inline after core/job observations; the combined review stream has no
bounded pending-event policy. A slow read can delay later review sections.
The separate playback task now delivers pending seeks before its optional
post-publication refresh; this does not bound the observation consumer.
Coalescing requires one retained worker, one replaceable pending request and
explicit cancellation/invalidation while preserving awaitable preparation.
Scale and burst behavior still need native qualification; query-plan evidence
does not establish UI latency or explain a full-suite duration limit.

### Dictation gaps

**Not applicable (D640, Nov 2026).** Portavoz 2.0 removed dictation, so its
capture, delivery, clipboard, recovery, selection rewrite, spoken correction,
translation, cold-start, setup and measurement gaps left this list; their field
validation belongs to Secreteo. What an upgraded library still needs is under
**Releasing a 1.x dictation ownership on upgrade**.

### Native harness expected-modal positive control

The shared native harness still has an open expected-modal positive-control
counterexample. An attached synthetic alert accepted the exact Unicode text,
but its choice click did not produce the required completion effect; XCTest
reported a non-finite pointer rectangle. Owned cleanup completed and the
validator refused qualification before the product catalogue ran. This does
not establish a product defect, denied authorization, or the cause of the
missing action. Diagnose native geometry and editing handoff at that call site;
do not waive the control, replace its failed receipt with a retry, or infer
complete local UI qualification from separate native journeys.

### Releasing a 1.x dictation ownership on upgrade

Portavoz never claims dictation. At each launch the shipping build gives up an
ownership 1.x left behind (`relinquishForRemoval`), so Secreteo can own
dictation alone; Dev builds and disposable libraries never touch the shared
state, and a release that finds the lock busy is logged and retried at the next
launch. Not yet observed on a real Mac upgraded from 1.x with Secreteo installed.

### Shared model store on a real library

Fixtures prove adoption, consent and removal (D631), and `make test-model-gated` loads
Parakeet, diarization, Whisper and Silero from read-only files in a scratch store
seeded from `Portavoz/Models`. Still unproved: an installed build moving a real library
at first launch, the first Core ML specialization after the path change, and the MLX
summary model loading from read-only files. The gated tests read only the legacy
folder, so a Mac whose models exist only in the shared store fails them as absent, and
they need a shared-store seed before that folder retires.

Parakeet v3, Whisper (and its tokenizer), Pyannote diarization, Silero VAD,
resident MLX summary runtimes, and the research-only Nemotron CLI loader now
retain shared-store `ModelStore.ModelLease` deletion locks through loading,
residency, and active jobs so removal by another app defers instead of deleting
in-use weights. Two processes with the same consumer, such as two copies of one
build, can still let an adoption already staging undo a removal.

A second app waiting on another app's install reads as checking local files, with no
percent, although the store reports the other app's progress.

### Main-thread stalls in hosted UI journeys

`DictationPracticeUITests`, deleted with the dictation entry points in 2.0, failed
intermittently at a 5 s wait for the delivered text, later 90 s because the journey
proved delivery rather than latency.
Five hosted probes of 12 to 30 iterations measured the second click to the field: timers
off the main thread fire on time at 0.26 s, while the main queue waits a median of about
1.5 s, about 20 s at the 90th percentile and up to 60 s. Samples show the main thread
blocked in `CAContext waitForCommitId` under `RBLayer display`, waiting on the
WindowServer, or running XCTest's in-process accessibility snapshots, with no Portavoz
frame holding it. A process activity, a frozen waveform and a display kept awake do not
remove it. The root cause is open, and it has not been measured on a physical Mac.

### macOS 15 Sequoia runtime awaits a real Sequoia launch

D722 lowers the floor to macOS 15 while hosted CI only builds and tests on
macOS 26. Two manual checks launch the app on macOS 15 (D746): the
`sequoia-smoke.yml` workflow on a hosted runner and `make vm-smoke-sequoia` in a
local virtual machine. They prove that the app opens its database and services,
stays alive and leaves no crash report; they do not look at the window, onboarding or Settings.
The guarded Foundation Models, SpeechAnalyzer and App Intents paths are proven
at compile time and by the packaging load-contract check, not on Sequoia.
`-simulate-sequoia-capabilities` reaches only the app capability state,
the Apple Speech choice, the Translate menu and the First Listen copy, through
unit tests; direct `FoundationModelSummaryProvider` callers (catch-up, next
question, Ask, meeting type, brief, objectives, speaker naming) still take the
Tahoe path under it, and no UI test runs with it. A release candidate still
needs onboarding, Settings, one recording, transcription, summary and Sparkle
update on a physical or virtual macOS 15 Mac, plus a look at the Home, Ask,
Radar and Meeting Detail toolbars, whose trailing actions use `.automatic`
placement below macOS 26.

Transcript translation stays Tahoe-only: the headless
`TranslationSession(installedSource:target:)` the worker uses needs macOS 26,
so Sequoia disables the Translate menu. A `.translationTask`-driven path, as
live translation uses, would bring it to Sequoia.

### Release notes in the real update window

The real `generate_appcast` embeds and signs the notes (D630), but they have not been
seen in Sparkle's update window. A release candidate needs one look at emoji, list
spacing and dark mode, from an older build updating to it.

### Meeting translation quality and scale

D595 translates row by row with Apple's installed languages. Translation quality
of conversational meeting speech, the time a long meeting takes, and how often
language detection leaves short mixed rows untranslated remain field validation.

### Decision recall on long local summaries

The agreed-only decision rule lives in the final summary pass. Map-phase notes
for meetings longer than the local context still compress without it. On a
three-hour meeting, the 4B model then kept fewer decisions: two per run, against
three to five before the rule. The 35B model kept six to eight, against thirteen
before, four of which were not decisions. A first try that also told the notes to
mark proposals made the 4B file a proposal as a decision again. Whether notes
can mark agreement and recover recall without bringing proposals back needs
runs on more long meetings.

### Queued audio imports across a restart or remount

Before copying, a queued import compares the source's `fileResourceIdentifier`
with the one recorded at admission. Apple documents that identifier as not
persistent across restarts, and it includes the volume device number, so a
pending import from an external or remounted volume may fail as
`sourceChanged` after a restart and require a fresh selection even though the
file is unchanged. The original is never modified. A restart-stable identity
(for example volume UUID plus file ID) needs verification on macOS with internal
and external volumes before it replaces the current check.

### Keychain replacement and the file-based keychain trust list

The release app keeps its secrets in the Data Protection Keychain and moves each
login-keychain item on its first read (D743). These limits remain:

- The keychain behavior was probed with signed builds on macOS 15.6.1, but the
  app itself has only run against an injected Security boundary. The check in
  `docs/RELEASING.md` is required before the first release that ships it.
- Secrets do not move to a new Mac with Migration Assistant: voices are enrolled
  again, and the license should be deactivated on the old Mac first.
- If 2.6.0 saves a secret after a downgrade while an erased login copy exists, it
  writes both. After upgrading again, the login copy stays readable until that
  secret is next saved or deleted.
- After deleting a voice and then downgrading to 2.6.0, an erased voice key can
  stop saving a voice there. `portavoz-cli voice delete` clears your own; for
  remembered voices, delete the `app.portavoz.voice-gallery-key` login item.
- A read that races a deletion and then crashes before its last check can bring
  the deleted secret back.
- Settings shows a token as not saved when the Keychain refuses to read it.
- The BYOK host and its key are stored apart, so a key can outlive the host it
  was saved for.
- Voice files that a local build saved before it had its own folder stay in
  `Application Support/Portavoz`, with any voices whose agreed time has ended.
  Local builds never touch them; `docs/RELEASING.md` explains how to remove them.

### Live Parakeet token-delivery ownership needs field qualification

The earlier end-time filter lost origin/boundary/subword content; unfiltered
passthrough then produced massive replay beyond left context. The rejected
start-frontier candidate improved aggregate WER but retained words that the
native decoder withdrew. On the declared repeated English sample, native final
had 54 words/WER 0 while that adapter had 57 words/three insertions. Updating
stock FluidAudio to the reviewed latest snapshot alone preserved all eight
public-cell score objects, including the adapter damage. These adverse results
remain evidence, not accepted quality.

The current explicit producer contract (D559) exposes retained/stable token
positions and terminal/error authority. The meeting consumer commits only
stable positions and replaces/clears the mutable preview. Deterministic tests cover
retirement, equal-time subwords/repetition, empty clears, EOF/failure, cancellation
and job/meeting/channel isolation. They do not establish model quality,
population accuracy or backend quiescence. Local matched
installed-model checks establish literal native/production/meeting
parity and preview cleanup on the declared eight observations. Current live/batch
diarization and public AMI calibration also retain their bounded baseline. These
checks cannot certify first-stable-commit latency, concurrent process
resources, field review or exact-head hosted evidence; those remain separate
gates, not borrowed from the prior SDK or a synthetic-green reducer.

Native recognition errors also remain separate: latest stock native final on
the declared repeated ES/mixed cells had 7.41%/14.81% WER, and silence emitted two
words. Consumer parity must not relabel those errors as correct speech or hide
them with suffix trimming. A separate twelve-repeat batch comparison keeps
stock/fork text identical in the three declared speech cells, but its mixed
code-switching cell still has 40.74% WER. Its inputs differ from the six-repeat
live observations and cannot rank those lanes. Upstream FluidAudio 0.18.5 now
carries the same authority contract (D692), so the temporary fork is retired;
its seam-decoding changes still need the evidence in the next section.

Unmarked producers retain `CaptionCoalescer.trimOverlap` and its literal-repeat
trade-off. Apple range previews keep their own authority; this contract does not
silently change another engine, add speech admission or promise awaitable cleanup.

### A global tap keeps its chat exclusions

A global system tap leaves out the messaging-first apps (WhatsApp, Signal,
Telegram, Loom, Lark/Feishu, Gather) that are outside a call when it is built.
A chat call answered later is therefore missing from "Them" for that recording,
and a chat helper process spawned later is not excluded. Per-app taps do admit
such a call.

Automatic and Meeting apps capture also start with a global tap when no
recognized app is open at Start, and stay global when one opens later. Over
AirPods, using their microphone silences that tap, so a call that starts later
can be missing there too.

### Per-app capture joined after Start awaits field evidence

Later processes of the apps selected at Start and call apps that open or start a
call after it join the per-app tap, but Start still fails when none of the apps
it selected has reached Core Audio yet (Dia, Vivaldi, Opera and Comet are not
selected until they do). The aggregate device uses
`kAudioAggregateDeviceTapAutoStartKey`, whose documentation says the device
waits for the first tapped audio; a recording that starts in silence must prove
on real hardware that `system.caf` still lines up with `microphone.caf` and
that the silence notice appears. The same check is pending for a call that starts
after Record over Bluetooth, and for calls in Dia, Vivaldi, Opera and Comet: each
join rebuilds the tap and leaves a short gap that is padded with silence.

### Late calls join a few seconds in

An app joins an active per-app tap after two 3 s polls hear it in a call, plus
the 0.5 s wait, so up to about 6.5 s of the call can be missing. A browser or
chat call that never opens the microphone, such as a listen-only webinar in a
browser opened after Start, never joins. Sounds that last that long can still
count as a call: media or repeated notifications in a meeting app, or a voice
search while the same browser plays media. An app that joined stays until Stop.

### Upstream FluidAudio 0.18.7 matched public evidence and remaining field gates

D724 advanced the upstream `FluidAudio` pin from `0.18.5` to `0.18.7`
(`a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb`) with matched `portavoz-cli`
public-clip evidence: Parakeet v3 batch ES (`3.25%` → `3.25%` WER, peak
footprint `73` → `67 MiB`), batch EN (`19.35%` → `19.35%`, `50` → `45 MiB`),
batch mixed (`9.94%` → `10.53%`, +1 boundary word, `54` → `47 MiB`), live 30 s
mixed (`14` finals / `31` volatiles / `344` chars unchanged, peak footprint
`54` → `40 MiB`), and synthetic Pyannote DER (`75.8%` and `50.5%`, identical).
Cohere Transcribe 2.0 FP16 (`transcribeLong`, auto-language) scored `1.95%` WER
on ES, `7.26%` on EN, `12.87%` on tightly interleaved ES↔EN code-switching, and
held flat `+49.9 MiB` physical footprint across a 2 h 05 m (`7,500 s`) probe.
Real-recording owner field gates remain open: the 56 recorded field phrases,
public AMI diarization calibration at the 0.25-second collar, live/batch
two-speaker real-meeting recordings, and a real >2 h meeting Refine with
Cohere 2.0 FP16 on 16 GB hardware (peak RSS `7.86 GiB` from mmap weights +
full-file Float32 PCM buffer).

### Speech-gated Refine needs quiet-speaker and language evidence

D603 was measured on one English meeting with Spanish room speech. Silero's
0.5 threshold still needs evidence from a soft-spoken participant, music or
hold tones, and long monologues. Automatic Refine now only chooses English or
Spanish per window, so a meeting in another language needs a fixed
transcription language. Whisper still loads the whole channel into memory
before segmentation, about 650 MB per channel for a three-hour meeting.

### Word-timed speaker attribution misses live-caption recordings and stays opt-in on Whisper

D728 attributes multi-speaker segments by word timestamps for recordings
transcribed by the post-capture Parakeet job (via local-only `v74`
`segmentWords` hydrated in `postCaptureDetail(_:)`), Refine and Import with
Cohere Transcribe 2.0, and CLI `diarize` and `summarize` with Parakeet. A
normal recording with live captions skips that job: Stop diarizes the live
captions, and no live engine (Parakeet revision stream, Nemotron,
SpeechAnalyzer) emits word timings, so it still splits proportionally
(`noWords`). On Whisper Refine and Import, `WhisperEngine` maps WhisperKit
`WordTiming` arrays via `WhisperEngine.mapWordTimings` (`100%` alignment
eligibility across `267/267` measured AMI segments) and shifts `words` across
VAD windows (`TranscriptSegment.shifted(by:)`), but keeps
`WhisperEngine.defaultWordTimestamps = false` behind an explicit opt-in: paired
Apple Silicon runs (`whisper-large-v3-turbo`, AMI `IS1009a` 14.0 min VAD and
180 s VAD/whole-file) showed WhisperKit's `wordTimestamps: true` mutates the
decoder's `seek` cursor (`TranscribeTask.swift:221-223`), diverging text and
dropping spoken utterances (`exactTextMatch = false`, `1,429` word diffs on
14 min VAD; `37 → 34` segments dropping a spoken sentence on 180 s whole-file;
`+34.4%` overhead on 180 s VAD, `+2.6%` on 14 min VAD). Closing this needs live
word timings carried through caption coalescing and an upstream WhisperKit
release that computes word timestamps without mutating `seek`.

### Merging a split voice still takes a tap, and some views ignore it

A 1:1 whose other person is split into two voices reaches its first summary as two
people until the merge suggestion is tapped (D691). Folding it automatically needs a
different design from the merge correction: written as corrections nobody asked for, the
fold blocks splitting or hiding its lines and changes the revision that evidence, cards
and translations check. The follow-up computes it between speaker attribution and
publication, and on a Refine draft before it is applied, so only one cast is ever
published; a device-local record of which lines came from which voice backs "Separate".
It needs a time limit that falls back to not folding, must not fold again after a
"Separate", and amends D691. A wrong fold would sync as the accepted cast, without that
undo on the other Mac.

A manual merge has limits of its own. Merged lines cannot be split, hidden or joined, and
"Separate" disappears once one of them is reassigned. A transcript translation queued
before the merge is dropped without a notice. Meeting Detail and CLI Markdown exports still
count the merged voice, and a summary regenerated by hand still offers it as a task owner.
The library Markdown backup, enhanced notes, `portavoz-cli` meeting output and Insights
talk balance read the lines as first attributed. Automatic naming still counts the merged
voice: it can take the remembered name both halves match, or keep the calendar's
one-to-one rule from naming the voice that is left.

### The calendar can name the wrong person after a group call

The one-to-one rule (D694) counts the names an invite can use, not the people on it, so a
group call where one usable name is left names the only unnamed voice after that person.
Counting guests ships with the fold redesign above, because both decide when a call is a
1:1. The count has to come from addresses over every matched copy of the invite.

Shapes it must read, "Ana" being the one usable name (R: main names the wrong person or
may, and the count must stop it; K: a real 1:1 that must be named Ana):

- **R, another guest is there:** without a name, with a blank one or only an address; without
  any address; called Ana too; called like the user (full name or first name); called like a
  glossary entry; an organizer missing from the attendees, also when called Ana; an invited
  group (counts as two); added only by a second copy (main misses it only when it has no
  usable name).
- **R, placeholder addresses:** EventKit gives everyone invited by name alone
  `invalid:nomail` and an empty mail address a bare `mailto:`, so each such guest counts alone.
- **K, extra entries that are not guests:** a room, a resource, a shared Google calendar as
  organizer, the user or Ana organizing under a principal URL instead of a mail address.
- **K, two copies:** same or different identifier; each marking a different address as the
  user; only one naming her.
- **K, the user:** not on the invite, organizing, or unmarked under their full name.
- **Neither:** no event, only the user, one guest without a usable name, or two overlapping
  1:1s name nobody.

When no calendar marks the user and exactly two people share the invite, the one whose name
fits the user's, short forms included ("John Young" for "Johnny"), is the user; if it fits
both or neither, or a third person is invited, nobody is assumed to be. When the user goes by
one word, the Mac account's full name says which guest they are. What the invite calls the
user must still be protected when a rename or an Undo rewrites the summary.

Three cases a first implementation got wrong, and main gets right except where noted:

- The organizer is marked as the user but their attendee entry is not, and has no name. The
  mark must survive matching the two entries. With an unfamiliar name main names nobody either.
- Ana is invited by name alone and the invite is in two calendars: she is one guest, although
  the placeholder address cannot match the copies.
- The user is "Johnny", nobody is marked, and the guests are "John" and Ana. Taking John for the
  user may decide the automatic name, but the rename sheet must still offer John.

### Call-ended thresholds need field evidence

D604's quiet thresholds (about -50 dBFS remote, -40 dBFS microphone, 2 s
smoothing) and its 3 + 5 minute timing come from one MacBook meeting. Field
evidence is still needed for long screen-share silences, hold music, a noisy
room that keeps the microphone above the threshold, and the notification
actions while the app is hidden or the Mac is locked.
Meeting/question identity fences now reject withdrawn or stale actions;
`CallEndedNotifierTests` hold authorization and publication through a fake
Notification Center. Actual operating-system delivery, withdrawal and
action timing across recording sessions still require integrated qualification.

### Live current-speaker gate needs field evidence

D673's microphone speech gate (peak about -40 dBFS, 0.2 s to enter, 1.2 s of
quiet to leave) counts a microphone sample as speech only when it is louder
than the recent incoming peak, so loudspeaker bleed does not make you the
current speaker. Those values come from unit fixtures, not meetings. The
`~/PortavozField` recordings still need replaying through `RecordingLevelBuffer`
for built-in and external speakers, headphones, a quiet user talking over the
remote side, and keyboard noise while taking notes.

### Only calendar starts link a recording to its event

D683 stores the event identifier only when a recording starts from a calendar
event (the hero, the agenda or the reminder). A recording started from the
active-call nudge, the menu bar, a hotkey or an App Intent while an event is
under way carries no link and its next occurrence falls back to the title.
Resolving the single event that covers the start in `StartRecording` would
link those too, but it also changes their title and needs a rule for
overlapping events.

### Short-reply confidence floor is not field-tuned

Quiet short replies ("Sí", "OK", "mhm") survive the noise filter down to a
0.15 confidence floor. That value was chosen without field scores; real quiet
replies and replies hallucinated on silence still need measuring.

### Speaker echo thresholds need more rooms and devices

D602 was calibrated on one MacBook built-in speaker/microphone meeting, where
it separated 21 echo rows (13-35 dB) from the user's own rows (under 7 dB). The
10 dB row threshold, 0.8 gain quantile and 0.5 coupling floor still need field
evidence from external speakers, a display's speakers, a loud room and a quiet
user who talks over the remote side. Live captions still show echo rows until
post-capture processing replaces them, and playback still mixes the raw
microphone.

### Closed-row revision after microphone echo replacement

A synthetic controller call-site sequence reproduces a case in the shared
coalescer: remote text, an overlapping microphone echo, then its direct system
copy can remove the mic tail and extend the preceding remote row. D545 reports
the earliest invalidated row, and `RecordingController` now purges removed echo
identities from live translation, rolling summary, and live speaker labels while
invalidating reopened rows so live translation re-queues them, stale in-flight
translations are rejected, and rolling summary re-admits their updated text.
Physical source attribution is still not evaluated by this synthetic cross-channel case.

### Accepted live input survives interrupted recordings

**Implemented:** explicit notes and objective changes commit to canonical context
rows before UI acknowledgement. Stable identities, removal tombstones,
recording-only mutation fences, ordered Stop draining and recovery preservation
replace the former in-memory-only acceptance. Write failures retain the change;
retry/discard and any pending Stop belong to the recording controller, including
across Library navigation. No-audio recovery does not discard accepted input.
See the storage/app specifications and the recording-input application and
real-app journeys. Unsubmitted drafts are still memory-only; this does not claim
that text never submitted or a write rejected by the filesystem was durable.

### External live-database writer contention and single-owner boundary

File-backed `MeetingStore` instances now open a WAL-mode `DatabasePool` with a bounded 5-second `busyTimeout` (and off-`@MainActor` startup migration in `AppLaunchModel`). Independent read transactions (`portavoz-cli`, MCP server, diagnostic readers) no longer block `StopRecording` or background job claims. If an independent external **writer** holds `BEGIN IMMEDIATE` beyond `busyTimeout`, `SQLITE_BUSY` / `SQLITE_IOERR_LOCK` still surfaces explicitly, accepted input remains unchanged, and retrying `StopRecording` completes after the lock releases.

Distinct app bundle identities do not establish library isolation: production-mode
Dev and release composition both select the same default database URL. The
single-owner assumption is not a cross-process recovery lease. Side-by-side
validation must use separate disposable copies; concurrent production owners and
their recovery interaction are not qualified by the single-process tests.

`make install` now stops after signature verification and registration, without
opening the default library (D556). Explicit disposable validation uses
`-use-temp-store`. This removes installation-triggered startup, not the shared
database identity of an ordinary manual Dev launch. It does not retroactively
prove an earlier library unchanged or qualify concurrent production owners.

### Source-size boundaries

The 2,400-line test-file check is a file readability limit, not a limit on an
extension-split test class and not evidence of independent behavior coverage.
The architecture suite still contains many source-spelling assertions across
multiple files. Import-direction and composition-authority checks remain useful;
behavioral spelling ratchets should migrate to reachable integration/UI tests
when their behavior is changed, rather than an arbitrary aggregate class cap.
The objective count-delta ratchet has been replaced by a real coalesced-arrival
journey; this does not claim the rest of the suite has been migrated.

### Shared-desktop UI qualification remains conditional

Disposable main and Settings windows request zero-screen placement when their
AppKit capture views attach. This is not continuous ownership of the desktop.
An interactive multi-display run exposed negative-coordinate Settings controls
after launch, and its recording also showed an unrelated application in the
foreground. The controls remained actionable, but the placement assertions and
individual timing budgets correctly rejected qualification. That evidence does
not isolate a product window-lifecycle defect from external focus/placement
interference, and a later passing focused journey cannot qualify the failed full
run retroactively.

Keep the zero-screen assertions, exact catalog, English gate and timing budgets.
Do not add positioning loops, dismiss other applications or stop unrelated tasks
merely to obtain green results. A valid full run needs an automation-capable
desktop that preserves its interaction context; any lifecycle change must first
reproduce the problem at the actual window attachment/presentation boundary.
Hosted CI and a local interactive run remain distinct evidence.

The current unattended catalogue contains 191 journeys with 191 individual
ceilings. The budget's retained 109-case historical and 105-case D382 comparison
summaries are historical calibration, not a matched qualification of that
catalogue. The 2,020-second total (D610) and 30-second p95 remain blocking by
default for local/stable-Mac integration and release runs; the hosted workflow explicitly
makes wall-clock drift advisory after complete functional success. A green
hosted result therefore does not certify those local timing gates.

A complete hosted run of the immediate main ancestor already exceeded those
unchanged ceilings with the same 140-case catalogue and runtime parser. This
establishes prior hosted drift, not stable overhead in local main or a cause in
a later product change. Local main comparisons interrupted by a guard and
focused/partial runs cannot establish that baseline. Qualification still needs
one clean complete main control and the candidate in the same isolated desktop,
OS, Xcode, fixture and measurement policy. Preserve source/selector identities,
all input and interruption guards, and every threshold; stop on interruption
rather than retrying until a result passes. Toolchain differences require a
controlled comparison, not a presumed correction factor.

The native same-application sheet positive has also encountered an unattributed
own-app `Other` surface while focusing its accessory editor. The guard completed
cleanup without typing or choosing anything, so the native prerequisite failed
before the product catalog started. A separately instrumented observation reached
the expected editor and choice; that did not reproduce or identify the original
surface and is not a fix. Preserve the failed control rather than weakening its
effect checks or treating the later diagnostic as full qualification.

### Unexpected system interruptions invalidate UI qualification

A retained real-app execution proved that XCTest's default interruption monitor
could answer a microphone permission prompt despite the absence of a custom
handler. Its requesting executable remains unattributed: the displayed app name
alone is not evidence that another application caused the interruption. Keep
that failed run failed.

D527 replaces the unsafe no-monitor assumption with a content-blind callback
that cleans its owned fixtures and stops the test/worker before fallback. The
separate repeatable harness exercises the real base and cleanup in synchronous
and asynchronous cases, with positive controls for observable action/choice
effects. Its controlled synthetic windows are not actual TCC/authentication
qualification on every supported macOS version. No test should request or answer
a system privacy decision to manufacture that evidence. An unexpected prompt,
failed owned cleanup, or later worker restart still invalidates the invocation;
physical OS coverage and unexplained earlier failures remain separate.
On Xcode 27, the original attempt to record an XCTest issue from the callback
can synchronously reenter actor-isolated asynchronous teardown and deadlock.
D553 removes that recording call, not the fail-closed outcome: the owned worker
exits after a content-free stderr receipt, and the native validator still
requires the exact failed test, cleanup and absence of continuation. Controlled
local passing controls do not certify an unseen permission prompt or every
supported macOS version.
Earlier synthetic control receipts proved process absence but did not detect an
overlay crash at its actor-isolated exit callback. They are not sufficient
cleanup evidence. The corrected main-queue callback must also acknowledge its
execution; fresh controlled and hosted qualification is required. Notification
Center metadata alone still cannot attribute a hosted alert to that crash.

### Skills accessibility audit times out on Xcode 27

`SkillsSettingsUITests/testSkillReceiptRestoresKeyboardFocusAndPassesAccessibilityAudit`
fails three times out of three on a local Xcode 27.2 host: its
`performAccessibilityAudit(for: .sufficientElementDescription)` call returns
`accessibilityAudit` error -56, "Audit failed to complete in time". The other 118
English release cases pass on that host, and the same test passes on hosted Xcode 26.6
in the `main` and `release/2.0` nightlies. The 2.0.0 candidate accepts the hosted
evidence for this one case.

The cause is the host, not Portavoz. On Xcode 27.2 (27B52) with macOS 26.6.2 (25G83),
every audit returns -56 after about 15 seconds with no issues, whatever it audits: the
main window alone, Settings, the receipt, or TextEdit's open panel. The Xcode 27 SDK
offers only the app-wide `performAccessibilityAudit(for:_:)`, so narrowing the scope is
not available. The run reports the failure as a declined test-app exit in
`UITestStorage.finish`; the audit error is in the test log.

Before CI moves to Xcode 27, a hosted probe must show this test passing on the Xcode 27
runner image. If it also times out there, report it to Apple and keep CI on Xcode 26.6
until a fix ships.

### Compact-window correction reachability has focused evidence only

The 1.1 layout removed the fixed 240-point artifacts box (the area now
measures its material and caps at half the column) and moved the rail's
sections behind lenses, but an actual 620-point window still left a one-point
transcript viewport below material and the player. The correction action was
absent from accessibility before any scroll attempt. D549's focused reading
panes preserve the player and make the real correction action reachable in
620-point and native-minimum windows; its bilingual real-app journey reached
the editor in both geometries. This is focused evidence, not a passing full
catalog or proof of all window sizes and assistive modes.

The ordinary bounded `revealVertically` helper can fail to reveal a correction
control in a short transcript viewport. Wheel-response calibration and
pending-input attribution were withdrawn after a compact real-app failure and
a native counterexample combining dropped input with amplified delivery. The
individual native delivery shapes passed; the combined shape did not. Neither
an aggregate pass count nor a restored ordinary window closes this limitation.

The new fixture forces compact geometry after native window restoration and
asserts the actual AppKit frame, rather than trusting a requested size. Its
focused journey reaches the existing bounded helper and correction editor;
it does not change the wheel algorithm or qualify composed dropped/amplified
delivery outside those layouts. The first cumulative gate stopped in the
asynchronous interruption control before product tests. A later single-build
product catalog passed the compact journey in both locales and all 123 Spanish
cases; English passed 121 of 123. One English journey saw its synthesized
Objectives click leave Summary selected, and another was correctly stopped by
a foreign foreground window. Both locales exceeded the unchanged full-suite
runtime budget. These are failed qualification receipts, not a green bilingual
gate or evidence that the compact correction itself failed. Native safety,
host stability, full bilingual product/runtime qualification, and physical
macOS coverage remain separate pending gates. See D533 for the separation
boundary.

The first exact-head hosted run exposed a separate integration gap: its
ordinary window also entered compact mode, while older Meeting Detail journeys
expected Summary and Transcript simultaneously. The new correction journey
passed in both locales, but summary/notes/commitment controls were absent
until Summary was selected; twelve Meeting Detail journeys failed in each
locale and the Spanish public showcase also failed. The follow-up candidate
routes evidence seeks back to Transcript and makes those journeys choose the
responsive pane explicitly. A later exact-head hosted run of that candidate
passed all 125 functional cases in each locale, including the compact journey.
Its full-suite runtime still exceeded the unchanged budget (EN 1,922.448 s with
16 per-case breaches, ES 1,755.936 s), as did the first run (EN 1847.868 s,
ES 1596.299 s). Functional evidence is not runtime qualification.

### 1.1 layout items deliberately kept as they were

The "sin ruido" pass (D536/D537) stopped short of four proposed changes, each
for a reason the code records: the live Apuntador stays in the D504 split
(captions above, assist panel below, user-owned divider) with a state chip
rather than becoming a right-hand panel, because the split's floors, budgets
and journeys are qualified and a side panel is not; the Automations pane keeps
its history as a section rather than a tab, because thirteen journeys address
receipts in the same pane; Ask keeps its By person / By topic segmented
surfaces, because six journeys select them by identifier; and meeting-skill
proposals stay in the detail action row rather than under the summary. Each is
a presentation choice that can be revisited with its journeys.

### Native editor entry points retain independent evidence

A separate local Spanish journey reached Intelligence Settings through summary
failure recovery, then hit an app-owned interruption when selecting Voice. This
deep-link entry did not use the ordinary Settings field-editor handoff. The guard
completed owned cleanup, and XCTest restarted the worker for remaining tests;
their later success does not qualify that invocation. The exact requesting UI
has not been attributed from the interruption's frame alone. Review deep-link
entries as well as direct Settings openings, preserving the destination and
selected-engine assertions. The journey now uses the existing native editing
handoff after proving its destination; focused bilingual evidence covers that
boundary, but does not qualify an earlier interrupted full invocation.

A later focused invocation stopped at the initial Library row click, before
compact resizing or transcript scrolling. The seeded-Library helper's already-
hittable fast path returned before its native search-editing handoff. This is a
separate reachable boundary, not evidence against wheel-response conversion.
An adversarial real-app journey reproduced this omission with a focused empty
search and already-visible meeting: a normal key after readiness still edited
the query. The common helper now orders its handoff before that fast return.
Focused bilingual qualification covers the repaired boundary; full and hosted
qualification remain required. The interruption's exact UI still cannot be
identified from its frame alone.

Repository entry and topic confirmation exposed another native-editor boundary:
a field click can open an app-owned surface before field-targeted typing. Both
original invocations stopped with owned cleanup. Bare application typing passed
one real bilingual journey but was disproved by a native foreign-overlay control:
XCTest reactivated the app and wrote despite the overlay. A foreground-only
check was then disproved by a synthetic same-app alert: a newline accepted its
default choice without entering an interruption monitor.

Process ownership plus an explicit innermost-modal-contained anchor now covers
twenty native controls, including legitimate bilingual editing, foreign
interruption, unexpected same-app sheet and app-modal dialog rejection,
background-anchor rejection, and actual nested open-panel selection. The picker
controls prove exact Unicode file selection and refuse missing, background or
ancestor anchors; they do not qualify unrelated application journeys. Two surfaces stay outside the rule: popovers, and
a dialog nothing can click such as the floating Writing Tools affordance. An
unexpected popover with a default button is therefore not refused, and an
app-modal dialog whose hit point lies off-screen is not either. Real
journeys use the same admitted dispatch and preserve exact values, confirmation
and receipt assertions. Neither a focused journey nor these synthetic controls
qualifies an earlier interrupted full invocation. The original requesting UI
is not attributed from its frame; completion preferences and unrelated apps are
not changed. Public-API admission remains a point-in-time observation: a window
change after observation cannot be claimed atomically excluded. Full bilingual
and exact-head hosted qualification remain distinct from native controls.

An independent complete English catalogue passed every functional assertion but
still exceeded the unchanged runtime budget. Its capture-recovery journey spent
thirty seconds in final SDK `notRunning` observation after the body completed,
despite requesting ten seconds. The exact native state before that old delay was
not logged. Healthy final cleanup now polls the same public state predicate under
an absolute ten-second deadline after its captured native launch is known ended,
retaining the independent native inventory and scratch fences. A matched bilingual
comparison did not reproduce the rare delay or measure material aggregate savings;
it cannot qualify the earlier failed receipt or close the full-catalog budget.

A separate Background Work recording journey read both expected Settings statuses,
then an application-wide close shortcut closed the recording instead of Settings.
Its native video shows Settings behind the recording before the shortcut and still
open afterward; it does not identify what reordered the windows. The journey now
targets the unique Settings window's standard close button under native ownership
and stability checks. This does not qualify the earlier failed invocation or claim
that foreground changes are atomically excluded.

A later Spanish Background Work journey stopped during its first Settings-form
scroll after the indicator had opened Your data and the exact owner counts were
verified. XCTest reported an interrupting `Other` owned by the disposable app;
the guard completed cleanup before dispatch. The interrupted test did not
finish, so neither the element's frame nor the remaining passing tests identifies
the surface or qualifies the invocation. The same boundary can recur in an
English first-case invocation; predecessor activity and locale therefore do not
identify its cause. That route bypassed the ordinary Settings editor handoff,
but the omission and surface geometry alone do not attribute the interruption.
Subsequent read-only bilingual observations found the native search editor still
active before the wheel. The journey now guards that known editor state through
the existing value-preserving handoff within its original entry deadline; native
characterization observed successful handoff and released focus in both locales.
The original `Other` remains unidentified, and scoped success does not qualify
an interrupted catalog or prove that surface's cause is repaired. Preserve the
failed evidence; do not blame another application or dismiss an unknown surface.

A required native-controls invocation also stopped before its synchronous
foreign-overlay counterexample was armed: the arm click was dispatched, but
neither the armed status nor any overlay readiness/lifecycle effect appeared.
Owned teardown completed; the first two positive controls had passed. This is
unclassified fixture readiness, not a qualified negative control, an input-
authority failure or a product regression. The real-app catalog was not reached.
Diagnosis must distinguish an unobserved arm callback from a pending or failed
native application launch without loosening effect validation, increasing waits
or treating a later pass as attribution of this failure.

A subsequent full app catalog reached the Skills recap proposal but did not
observe its confirmation sheet after selecting the menu item. Retained owned-app
accessibility snapshots contain the meeting window but no confirmation sheet;
they do not establish whether the selection callback or preview completed.
Later cases explicitly refused an unrelated window interruption. Those refusals
do not retroactively explain the earlier missing sheet. Both failures remain
unqualified; successful native controls and hosted runs cannot replace diagnosis
of the missing presentation or full local bilingual evidence.

### Native search submission and screenshot ownership remain unqualified

Repeated real-app command-palette journeys retained the exact query and lexical
hits but produced no answer or citation after Return. Failure hierarchies show
an app-owned native completion window with zero results and keyboard focus.
That observed state is not proof of causality: isolated controls have not
reproduced it, and temporary composition uses a deterministic answerer rather
than a Foundation Models session. Diagnose the native editor and submission
call site; do not replace Return with another action, increase the timeout or
change host-wide completion preferences to manufacture a passing test.

An Audio Settings reachability failure also retained a target-window screenshot
containing foreground pixels from an unrelated application. An accessibility
query for the target window does not establish exclusive pixel ownership or
visibility. That capture cannot prove a layout defect and must not become a
public showcase asset. Keep diagnostics private, distinguish foreign occlusion
from product failure, and qualify screenshot ownership separately from keyboard
admission; point-in-time input checks do not certify a later capture.

### Unattributed asynchronous media-framework test crash

A full package-test process has terminated with `SIGSEGV` in asynchronous
MediaToolbox/CoreFoundation array handling. No application frame established the
initiating call, and focused playback workflow tests did not reproduce it. This
is unresolved: do not attribute it to an interleaved test-log line, dismiss it as
host interference, or use the focused pass as a complete gate. Further diagnosis
must retain the actual crash stack and exercise the real playback lifecycle
before changing production teardown or declaring the failure fixed.

## Product gaps (users feel them)

| # | Gap | Today | Missing | Plan |
|---|---|---|---|---|
| 9 | ~~**No recap email**~~ | **RESOLVED (Jul 25, 2026)** by the editable recap/share surface (D136); the confirmed review-first email-draft Skill was added in Aug 2026 (D327). | Physical composer handoff remains field evidence below, not missing product UI | ✅ |
| 10 | Native App Intents, App Entities, and protected entity Spotlight ✅ / Quick Look remains absent | **Start field-verified Jul 27; Stop and bounded entities implemented Aug 9; protected entity publication implemented Aug 10, 2026.** The SDK-only shipping source extracts exactly five actions, three entities, and three queries: Start/Stop and exact open actions for meeting, canonical person, and confirmed commitment (D139/D140/D324–D326); the dictation actions moved to Secreteo (D640). Tahoe+ uses immediate foreground modes while the compatibility property preserves Sequoia. Entity lookups are bounded, literal, database-backed, and route inside the chosen process with explicit recovery. On macOS 15+, one coalescing reconciler publishes all three entity types in a named complete-protection index from one consistent narrow snapshot; meeting entities preserve the released capped full-text body. The 14.4 path publishes meeting documents to that same versioned index, so there is no duplicate meeting surface. Stable, Dev, and UI-test identities remain distinct. Start's user-created Shortcut was field-verified from Shortcuts, Spotlight, and Siri. Stop/entity actions and entity publication are locally covered by metadata, unit/integration boundaries, and bilingual real-app handoff, but physical picker/search result presentation, Siri disambiguation, cold recovery, and registration still need Sequoia and Tahoe evidence. D141 still omits the unsupported duplicate `AppShortcutsProvider` | Collect Stop/entity publication and routing evidence on physical Tahoe Macs. Quick Look genuinely needs an extension target and stays planned | D139–D141, D324–D326; AUTO-3 field / QL M14a/M16 |
| 11 | Cross-device sync has no second-device product yet | **Band 6A–6C2 macOS vertical complete in code (D92–D97):** schema v14 remains the mutation authority; deterministic text-first envelopes replay atomically through encrypted private-zone records and durable exact attempts; D96 owns zero-touch consent/status/actions; and D97 adds one signed-capability-gated private container, process-scoped serialized wakeups, exact Developer ID release admission, and bilingual Settings. Audio, paths, voiceprints, secrets, and embeddings stay local | Production container/profile/account plus two-Mac convergence are still field gates before public enablement; the actual cross-device experience arrives with the 6D in-person iOS recorder shell. Audio remains a later separate opt-in | Band 6D / M14c; field pending |
| 13 | A meeting's stated priority has nowhere to live | **OPEN AGAIN (Sep 2026, D508).** Field evidence: a real standup declared its priority out loud and later put everything else on hold. Capture and transcription were exact, but the general summary reduced it to a per-person status line, the meeting produced zero action items, and the live Apuntador spent all 23 of its cards on ambient context. A stated priority is not a decision, an action item, a commitment or a topic | A deterministic detector shipped in D505, was widened in D506 and corrected in D507; each round closed defects and opened others, several worse — the plainest Spanish demotion read as a priority, the negation guard missing the apostrophe dictation emits, a question and its answer in one caption resolving to nothing. Because an accepted offer wrote into the objectives and from there into the summary, a wrong reading became a false line in the user's record, so it is withdrawn | Rebuild on `NLTagger(.lexicalClass, .lemma)` and `NLTokenizer(unit: .sentence)`, which remove the hand-kept vocabularies and token windows that failed three times, and gate it on an adversarial bilingual corpus rather than on field counts — five real meetings and 3 754 captions reported one detection and no false positives at every broken revision  [Research #92](https://github.com/johnny4young/portavoz/issues/92) adds an offline model comparison only; this gap remains open. |
| 12 | Suggested actions baseline is closed; Apuntador 1.0 now carries the finite release expansion | **SEVEN-ACTION BASELINE IN CODE (D317/D327–D328/D335–D343/D359/D369–D379/D381/D434):** Suggested actions Settings owns durable pause/enablement, indexed Recent/Waiting/Attention/Completed execution scopes, content-free causal receipt inspection, a bounded Suggestions-to-review queue with typed why/input explanations plus durable dismissal, explicit read-only reconciliation, unique content-free positional assistive names for repeated same-Skill offers, opaque review-in-context routing for meeting/commitment offers, proposal-UUID-only revocation while an execution is still durably Waiting, and safe failed-run guidance. Schema v41 binds new executions to one exact content-free subject and failure category: local recoverable meeting/commitment receipts can return to their original review surface, calendar recovery remains resident, and external/destructive unknown outcomes are verification-only. Verified non-failed meeting/commitment receipts can also reopen their current exact source without executing; this historical review remains available while Skills are paused or disabled, while calendar receipts stay resident. Receipt inspection now replays audit authority first and consults execution policy only for an otherwise-valid failed local recovery, so unrelated policy failure cannot hide historical source review or external/destructive verification guidance. A failed control mutation retains and disables the last verified snapshot; an explicit read-only reload adopts durable truth in the same Settings pane without replaying the ambiguous write. The proposal projection can explicitly refresh verified empty/populated state without polling; retained rows remain inert until the bounded read verifies them, and failure returns to the existing unavailable retry. Each activity scope starts with 20 visible rows, composes an optional exact available-Skill identity plus an optional past-day/week/30-day `updatedAt` range at query time, probes one bounded successor row before offering one expansion to the existing 50-row application ceiling, can explicitly refresh that selected scope/Skill/period/window, and can clear Skill/time filters from a verified no-match result without losing its lifecycle scope. It does this without false page-local empty states, false continuation, polling, infinite pagination, or unbounded view state. Failed actions retain their row, stale producers/open confirmations cannot override a committed dismissal, and begin/revoke has one SQLite-serialized winner. **PROGRESSIVE RELIABILITY IMPLEMENTED (D384):** full Ask now admits bounded exact progressive evidence/answers, replaces pending questions, rejects stale or late output, preserves evidence across typed model timeout/failure, and bounds per-window history. **SELECTED-ENGINE MANUAL ASK IMPLEMENTED (D385):** the explicit Library/command-palette route samples Apple Foundation Models, configured loopback Ollama, or verified embedded MLX per request; Sequoia can use Ollama/MLX, no selected engine silently falls through, prompts and output remain bounded, and cross-library Ollama attempts receive separate content-free global receipts. **SOURCE POLICY IMPLEMENTED (D386):** full Ask now requires an explicit Library or exact selected-meeting authority, cancels pending work on source changes, scopes all lexical lanes at SQL, filters bounded semantic candidates before publication, and keeps palette/CLI/MCP/brief consumers explicitly Library-only. **DIRECT WEB IMPLEMENTED (D387):** one exact public page requires one-request consent, uses a receipt-backed bounded direct GET, treats all page text as untrusted, answers only through the selected local engine, and preserves direct citations plus observed freshness when generation cannot finish. **INTERVIEW ASSIST IMPLEMENTED (D388):** one explicitly enabled active recording exposes the chronologically current remote question and generates only on request from bounded earlier same-meeting final captions; every published sentence has exact citations, and revision/disable/Stop/reset cancellation rejects stale output. **TYPED NOTES IMPLEMENTED (D389):** full Ask searches only explicit live raw notes through bounded bilingual FTS, keeps exact local-user/meeting/time/provenance citations separate from transcript/Web, excludes AI-enhanced notes structurally, and preserves sources across typed abstention/unavailable/failure/timeout. **BOUNDED PROACTIVE HELP IMPLEMENTED (D390):** every recording starts opted out; one synchronous source-closed policy admits at most three inert cards from open objectives or measured talk balance, with exact bounded finalized-caption evidence, pause/resume, deduplication, and no model, Web, persistence, or external action. **BACKGROUND WORK CENTER IMPLEMENTED IN CODE (D427):** one process-owned content-free projection exposes launch recovery, post-capture jobs, Spotlight, semantic indexing, and memory-graph state in Settings plus a compact non-idle indicator; existing schedulers remain authoritative, recording defers semantic/graph work, and no heartbeat becomes invented progress. **REVIEW-FIRST GITHUB ISSUE IMPLEMENTED IN CODE (D434):** one current pending action item with exact current transcript evidence can create one issue only after canonical repository entry plus exact title/body/citation/egress review. It reuses the existing Keychain token, exporter, and receipt-before-transport gateway; a post-handoff failure is terminal outcome unknown with no automatic retry. **STANDING BRIEF CONTROL AND EXECUTION IMPLEMENTED IN CODE (D435–D437):** schema v46 persists only exact current-version, reversible, local pre-meeting-brief authority; schema v47 binds one exact event occurrence to one immutable Skill owner, consumes a transactionally checked local-day budget, publishes one digest-verified local artifact atomically with the receipt, and recovers confirmed/recoverable-failed work through one signal-driven capture-preemptible macOS supervisor without polling. EventKit notifications are invalidation only, duplicate/manual ownership and prior dismissal fail closed, automatic attempts stop at three, and a persisted executing owner is never repeated. Schema v48 canonicalizes temporal identity at GRDB's durable millisecond precision. Bilingual Settings now exposes the closed template, 1...8 daily ceiling, inherited pause, enablement, deletion, bounded 20/50 history, explicit recoverable retry, and verified private artifact review through the same serialized owner. | Proposed rows and receipts intentionally cannot confirm or execute in Settings; deleted/legacy subjects, stale catalogue versions, malformed history, and missing direct calendar openers fail closed. Failed-run recovery additionally requires current enabled policy, and external outcomes are never made retryable from the receipt. Standing-rule creation/status/history, artifact review, explicit recoverable retry, and rule-mutation wake wiring now exist in code; integrated qualification, real EventKit/TCC delivery, physical accessibility/hardware, signed distribution, CloudKit, and field usefulness remain unverified. Exact preview and confirmation stay on the original subject surface. Broad Web discovery, installed-model measurement, integrated qualification, real GitHub/Keychain/network behavior, and physical field gates remain open. | Preserve the seven-action baseline and the finite D384–D390 Apuntador surfaces through exact 1.0 qualification; preserve and qualify D437's bounded reversible local standing rule without adding another unattended action. Broad Web discovery and additional external mutation kinds remain outside 1.0.0. |


### Portavoz 1.0.0 candidate scope and exit gates (D379/D381)

The prior six-action/six-graph freeze remains the safety baseline, but it is no
longer the release target. UI-test runtime qualification, progressive
reliability, selected-engine manual Ask, explicit source policy, consented cited
direct-Web pages, pull-based cited interview assistance, typed raw-note Ask, and
bounded source-closed proactive assistance are implemented. The finite product
surface is complete; remaining admission evidence is not a reason to add a
substitute feature, and a green local test cannot fill a physical or
distribution cell.

| Classification | 1.0.0 treatment | Measurable exit |
|---|---|---|
| **Release blocker — finite product scope** | UI runtime qualification (D382) and D384–D390 are implemented. Freeze this finite surface; admit only defect, reliability, test, and release-gate fixes while preserving explicit source/evidence policy, bounded work, cancellation, typed unavailable/insufficient states, and no autonomous external mutation. | Every slice has adversarial preflight, deterministic package/tooling evidence, minimum-safe real-app XCUITest, a local Conventional Commit, and updated durable truth. No optional workflow silently enters the sequence. |
| **Release blocker — autonomous realistic validation** | **FOUNDATION IMPLEMENTED (D383/D430/D431/D433):** canonical public-synthetic EN/ES meeting/interview/note ground truth covers exact claims/evidence, abstention, adversarial distractors, cancel/timeout/offline/provider-down/corruption/relaunch outcomes, content-free quality/latency budgets, and a 14-route loopback web fixture with citations, freshness, slow/partial/error/disconnect and hostile prompt injection. It requires no user meeting, Internet, account, or private payload. The direct-Web product adapter plus bilingual Web, interview, and typed-note seed-demo journeys are implemented. LIVE-0 provides a checksum-bound app-owned Release runner for the question detector, exact Interview/summary/translation policies, real-owner cancellation/relaunch, bounded process resources, and an opt-in already-installed Foundation Models challenger. The bundled bilingual serving detector passed the frozen targets on clean exact LIVE-1 feature commit `b660eff8`. LIVE-2 runs the real deterministic summary checkpoint and translation asset/retry/stale-publication policies inside the same content-free authority; clean exact feature commit `211d6188` passed every controlled-local serving target. Compact Qwen3.5 0.8B/2B descriptors are exact-pinned non-serving challengers only; their assets and Portavoz quality/resource evidence have not been collected. **REAL-APP LEAK/STABILITY OWNER IMPLEMENTED (D447/D448/D450):** one disposable Release copy runs content-free Apple at-exit leak checks over released/bundled Live Assist, deep Ask, and semantic indexing; product completion artifacts plus fatal-output rejection prevent an early dyld/tool zero-exit false green. Schema-3 evidence binds 100/100/10/10 in-process operations, stable valid citations for every repeated Ask, one canonical complete Ask pipeline trace, and fresh 1,024-segment file-backed corpora for every indexing operation so no repetition can be a no-op. Long-duration allocation/lifetime traces, retained-cycle coverage beyond the tool, non-Apple provider memory, cross-hardware stability, and the complete stress/no-crash matrix remain open. | Execute remaining ASR and compact MLX challengers only when their assets are deliberately present, without payload logs; pass remaining resilience, long-lived memory, stress, and no-crash gates; keep complete EN/ES seed-demo journeys for resulting product surfaces. Irreducible permissions, accounts, physical accessibility, and real-field cells remain explicitly external. |
| **Release blocker — source integration** | **PRODUCER IMPLEMENTED (D402/D438) AND REVIEW BASELINE FROZEN (D461):** a manual, read-only GitHub workflow now owns the receipt and admits only the exact current `main` merge with a current independent human approval, no outstanding change request, and one first-attempt successful hosted CI run containing the required current-SDK macOS suite, iOS portability compile, Sequoia suite, lint, and hygiene jobs. It checks out trusted `main` rather than caller-selected code and rejects side branches, stale ancestors, self/bot/stale/dismissed review state, duplicate unchanged runs, reruns, missing jobs, and caller-supplied proof flags. Before final review, the PR branch must converge the current `main` dependency graph and treat that two-parent head as new source for local candidate and hosted qualification; an older green receipt is historical only. The current candidate is still local-only and therefore has no receipt. | With explicit authorization, integrate the candidate through a reviewed PR, let exact-main CI pass once, rerun candidate automation on that integrated commit, then manually dispatch from `main` before another commit advances it and download the content-free source-integration artifact for the same version/build/commit. A push, PR, merge, or workflow dispatch remains a remote mutation and requires explicit user authorization. |
| **Release blocker — deterministic qualification** | **OWNER IMPLEMENTED (D391/D392–D401/D447–D467):** the schema-2 D147 ledger has explicit fail-closed cells for frozen scope, autonomous validation, the installed-model lane, authoritative automated performance, current-host resource/memory, long capture, upgrade/recovery, and complete bilingual XCUITest. One clean-commit sequential runner owns and validates those artifacts. It builds the exact Release CLI once, binds every performance harness to its SHA-256, and admits scale, semantic, and Spotlight independently only after ten bounded CPU/load/recognized-interference/no-other-Portavoz-app/power/thermal observations at 500-millisecond intervals across a 4.5-second span plus five source-independent SHA-256 throughput samples; the denser window closes periodic symbolication phase aliasing without changing thresholds, an active Portavoz app blocks even at zero sampled CPU, and JavaScript, non-Swift build, browser-automation, media-processing, and container/virtualization work now enters the same closed two-percent interference boundary; later XCTest, model, leak/symbolication, and resource work therefore cannot contaminate its own sample, while unsettled or unclassified external contention remains fail-closed through aggregate CPU/load. Readiness schema 5/policy v5 retains the active Portavoz app count, attributes interfering CPU only to a pinned closed executable-class vocabulary, and retains bounded calibration timings with numeric aggregates, never names, paths, PIDs, arguments, meeting state, or payloads, so a timeout remains actionable without weakening admission. Isolated resource processes also suppress the production-only opportunistic MLX descriptor verification; exact scenario preparation remains explicit, comparable samples stay in contiguous scenario-family blocks, and Summary force-verifies its pinned descriptor before measurement. Candidate contract schema 9 also requires one exact content-free zero-leak/zero-byte receipt across four real-app Apuntador paths with the fixed 100/100/10/10 operation matrix. Its fixed PERF-008 confirmation set still blocks a stable same-metric regression or an inconclusive set, while any selected clean ledger retains every observation, all three readiness receipts, binary identity, and digest. Its receipt is bound to one exact source identity; a prior receipt never qualifies a changed source. This durable product-gap contract defines that invariant rather than embedding an ephemeral latest-run status. | `make candidate-automation` passes and writes its exact version/build/commit receipt. Six model classes must execute rather than all skip; all 12 automated performance metrics are authoritative while the exact 13 non-autonomous metrics remain visibly not measured; all nine resource scenarios have three stable current-host samples; all four leak scenarios pass through the disposable Release app with exact per-path repetition (100/100/10/10); and the complete current EN plus ES XCUITest catalogues pass from one build. Scoped feature evidence does not replace this complete integration gate. |
| **Accepted hosted limitation — pre-case UI automation availability** | D429 classifies only the exact `Timed out while enabling automation mode` failure with no runtime receipt as hosted infrastructure. The pull request stays red with that classification until a rerun of the failed jobs or a new push passes. Assertions, partial suites, unknown exits, malformed evidence, and every unknown infrastructure signal remain blocking. | An attempt on that head completes every selected functional case and passes `gate`. This is hosted evidence only and does not replace the complete bilingual controlled gate or physical Tahoe validation. |
| **Unproven — fork and Dependabot pull requests through the gate** | `main` requires only `gate` (D623), and no fork or Dependabot pull request has run through it yet. Both get a read-only token and no secrets. | One of each reaches a green `gate` with the lanes it selected, or the cause of a stuck check is fixed. |
| **Release blocker — distribution** | Build the production-CloudKit-provisioned Developer ID artifact and independently verify the extracted app and DMG. | Signing, profile, notarization, stapling, Gatekeeper, appcast identity, and `distribution.json` pass for the exact DMG digest. |
| **Release blocker — physical/field reliability** | D147 requires built-in speaker/mic and AirPods on Tahoe, plus callback recovery, long-call, model-cold-start, and mixed-language packages. | All eight protocol-2 packages pass for the exact candidate identity. |
| **Release blocker — production sync truth** | **STAGED PRODUCER IMPLEMENTED (D404):** the D403 exact-ID builder now embeds the fixed 27-stage contract, and a strict owner runs the real app/CloudKit lifecycle over public bilingual scratch state. It enforces per-role chains and cross-role prerequisites, offline failure plus relaunch recovery, a live-process-bound APNs wake rather than polling or queued-after-launch delivery, two distinct run-scoped IOPlatformUUID host scopes split across Sequoia and Tahoe-or-newer, one shared original account, a genuinely different switched account, content-free receipts, and atomic final authority. Host-scope inequality is not hardware attestation. Packaging/unit/XCUITest remain non-physical evidence; no production-sync receipt has been collected. | With explicit authorization and the exact integrated candidate, build/copy the unchanged signed qualification app, assign one clean physical Mac to Sequoia and the other to Tahoe or newer, keep each scratch role store local, exchange only `run.json` and prerequisite receipts, and complete all stages against the production container/profile/account. Start `b.await-push`, wait for `READY`, copy its owner-written live marker to A, then run `a.push-source` without terminating B. Finalize only after explicit existing-library admission, bidirectional edits, retry/relaunch, silent push, tombstone, sign-out/in, real account switch/restore with fresh consent, pause, and remove-device converge. Otherwise Sync remains unqualified and no enabled-sync claim is made. |
| **Release blocker — physical assistive truth** | **BOUNDED PRODUCER IMPLEMENTED (D405):** one strict owner binds the exact candidate receipt and Developer-ID-signed Dev app to four fixed physical cells: VoiceOver and Voice Control on Tahoe-or-newer, each EN then ES. Six ordered public-seed checkpoints cover Library/search, Meeting Detail evidence/notes, Ask citations, distinct Skills actions and focus restoration, Interview Assist, and recording Stop/recovery. Receipts are owner-only, content-free, immutable, digest-chained, exact-process/host/build bound, and published only as an authority-bound pair. A fail closes only the owned Dev process and invalidates the cell. VoiceOver uses documented `NSWorkspace` state plus human observation; Voice Control remains honestly human-observed. No physical receipt has been collected. | After the exact integrated candidate passes automation, a trusted operator follows `ASSISTIVE-VALIDATION.md` without a pointer on physical Apple-silicon Tahoe-or-newer Macs. Complete both locales and technologies on their required same-platform host/build, retain every failure and start a new run rather than retrying green, assemble the exact inventory, and finalize the sibling authority/qualification pair. XCUITest and run-scoped host inequality do not replace the physical human observation or attest hardware. |
| **Release blocker — final admission** | **SCHEMA-2 LEDGER IMPLEMENTED (D391):** adjacent green evidence and prior-version receipts do not count; missing candidate, integration, sync, assistive, distribution, hardware, or field evidence remains visibly blocked. The production artifact now carries an exact source-commit stamp which the distribution verifier must read back before it can write its receipt. | All 29 D147 proof cells report `pass`, and the scorecard reports **PASS** for the exact version, build, commit, and artifact digest. |
| **Accepted 1.0 limitation / claim gate** | Quick Look is absent; exact semantic retrieval remains O(n); model-gated coverage remains a required local lane; graph authority stays relational and source-backed; other pending real-feature checks stay honestly open. | Release notes and marketing exclude any unverified performance, hardware, App Intent, graph, search, sync, web/provider, accessibility, or external-effect claim. A reproduced crash, data-loss defect, or D147 failure is promoted to a code blocker. |
| **Commercial launch blocker, not a free-release blocker** | Activation, revalidation, and deactivation against Polar are implemented but not qualified with a real purchase. The early-user grant (D712) is proven with fixture dates only; an update over a real pre-Pro library on a signed build is unverified. Polar's expired-key answer is matched by its exact detail text from Polar's source, not by a live expired key. Whether a Polar renewal extends the same key or issues a new one is unverified; both paths reuse the activation. Whether Polar's activate endpoint refuses an expired key is unverified; both answers are handled. An activation whose reply is lost may hold a seat that only Polar's customer portal can free, because the key-only API has no lookup by label. | Buy, activate, revoke, and move one license between two Macs with a pinned release build before selling PRO; let a test key expire and confirm a build released before the expiry stays Pro and a newer one asks to renew; a free candidate must not imply that commerce exists. |
| **Post-1.0 backlog** | Quick Look, broader user-authored actions, visual graph, broader graph CLI/MCP/sync/export, and alternate retrieval/ASR authorities remain unstarted. **Mobile foundation implemented (D438):** the shared Core/Platform/AudioCapture/Storage/Application/Integrations/Design targets compile for iOS 26, compatible commitment histories have a deterministic merge, and heavy Mac work has a content-free lease/CAS contract. There is still no iOS/iPadOS/watchOS app target, mobile capture owner, signed CloudKit adapter, transport/persistence composition, mobile UI/XCUITest host, model/resource evidence, PiP/Watch feature, or physical field proof. | Follow `docs/IOS.md` after 1.0.0 qualification: read-only text continuity → in-person mic capture → notes/review/corrections/commitments → explicit heavy-work handoff → bounded iPad/Watch feasibility. Require the autonomous and physical matrices there; never promote package compilation into a shipping claim. |

### Post-2.2 hardware, account, and field-gated horizon (Band D)

The macOS 2.2+ engineering milestones (WAL `DatabasePool`, bilingual verified citations, Executive Brief and due-date chips, Design/Client/Weekly templates, proactive live Apuntador and signal strip, long-meeting structured chunking on Apple Intelligence and MLX, review-first Linear issue export, opt-in Markdown vault auto-sync, and Phase 1–2 CI/test acceleration) are implemented in code. Four remaining items stay explicitly gated on physical hardware, production Apple/merchant accounts, or real-world acoustic corpora:

1. **Two-Mac CloudKit production sync qualification** — execute the 27-stage `production-sync-qualification-app` matrix across two physical Macs against the production CloudKit container/profile before turning Sync on publicly.
2. **Physical iOS companion app (`docs/IOS.md`)** — build the iPhone in-person recorder and read-only library companion syncing via CloudKit over the shared iOS-compilable core targets.
3. **Commercial PRO checkout & license activation (`docs/PRODUCT.md`)** — qualify the implemented Polar purchase, activation, and device-transfer flow with a real license before shipping paid PRO tiers.
4. **Field multilingual acoustic & echo calibration** — collect real-world mixed ES/EN batch WER (< 15% target) and loudspeaker-bleed suppression evidence across built-in mic/speaker and AirPods rigs.

## Answer timeout boundary

The monotonic admission correction (D480) prevents expired generated snapshots
and final values from winning merely because a timer or parent was scheduled
late. It does not provide hard interruption of a non-cooperative local model or
external receiver, nor certify an eight-second end-to-end request: evidence
retrieval has its own lifecycle and structured generation waits for child
teardown. The independent opt-in `AskMeetings.answerBundle` graph-synthesis API
now uses the same deadline with typed generation outcomes and bounded final-output
admission, preserving full evidence on failure. It still is not composed by any
released answer surface; its deterministic tests do not establish real-provider
latency, semantic answer quality, or a hard interruption of opaque generation.
Physical/model latency and cancellation field evidence remain open.

## Technical gaps (debt and risk)

| # | Gap | Risk | Plan |
|---|---|---|---|
| T1 | ~~WAV crash safety~~ | **RESOLVED (Jul 2026)**: capture migrated to CAF; legacy `.wav` readers keep a fallback. | ✅ |
| T2 | ~~**Taps + VPIO in the same process**~~ | **RESOLVED IN CODE (D125)**. See D125. | ✅ |
| T3 | ~~FM without a priority policy~~ | **RESOLVED (D29)**. See D29. | ✅ |
| T4 | ~~**Unmeasured Mac performance numbers**~~ | **RESOLVED (PERF-001/D137)**: `make perf-ledger` re-measures the unattended journeys against `docs/evidence/perf-thresholds.json` and fails a release on a budget miss. Battery stays an iOS-phase measurement. See D83, D137. | ✅ |
| T5 | Exact semantic retrieval remains O(n), although sub-10 ms packed Float16 + exact Float32 rerank removes SQLite `mmap` | `MeetingStore` removes `PRAGMA main.mmap_size` (eliminating SQLite's mapped-page SIGBUS I/O-signal hazard) and keeps normalized `Float32` BLOBs as the sole persisted authority while accelerating `searchSemantic` through a lazy contiguous `Float16` tile-scored index (`vDSP_mmul`) with an exact `Float32` top-shortlist rerank and automatic invalidation/pressure eviction. Multi-host 8/16 GiB and sublinear ANN index field qualification remain open for million-segment scale. | Keep exact `Float32` reranking as the correctness authority; collect the multi-host 8/16 GiB receipts before considering any approximate ANN index. |
| T6 | ~~Audio storage 126 MB/channel/22 min~~ | **RESOLVED (Jul 2026)**. | ✅ |
| T7 | CI does not run model-gated tests | **ACCEPTED with a compensating local gate (Q4/D380, Aug 2026).** Hosted CI cannot provide what these tests gate on: Apple Intelligence must be enabled interactively, Apple's contextual-embedding assets download through a flaky user-session service (documented failure even on a real host), and several suites need multi-GB sha256-pinned speech models or the owner's private enrollment audio. The compensating gate is `make test-model-gated`, a required pre-flight step in docs/RELEASING.md: it runs the six model/intelligence-gated classes in Release on the release Mac, fails when a filter matches nothing (rename protection), when a class skips entirely (capability absent), or when FluidAudio DEBUG output reaches the private lane, and prints every individual skip for owner review without echoing raw failure logs. The standalone target needs `PORTAVOZ_MODEL_TESTS=1` plus the two spoken fixtures (`PORTAVOZ_TEST_WAV`, `PORTAVOZ_TEST_CONVERSATION_WAV`); candidate automation runs the same classes with fixtures it generates itself and is the authoritative release lane | Revisit only if GitHub ships Apple-Silicon runners with Apple Intelligence, or a self-hosted runner is accepted |
| T8 | ~~No SwiftLint/format in CI~~ | **RESOLVED (Jul 2026)**. | ✅ |
| T9 | ~~FluidAudio pinned to a revision~~ | **RESOLVED (Jul 2026)**. | ✅ |
| T10 | ~~No unified local diagnostics/provenance surface~~ | **RESOLVED through D146**. See D115, D146. | ✅ |
| T11 | ~~Post-recording workflow is only partially durable~~ | **RESOLVED (D36–D43/D70/D73/D104; field-hardening Jul 16)**. See D36, D43, D70, D73, D104. | ✅ |
| T12 | ~~Persisted UUID read fallbacks create random identities~~ | **RESOLVED (Band 0 slice 0A)**. | ✅ |
| T13 | ~~Some library aggregates include soft-deleted meetings~~ | **RESOLVED (Band 0 slice 0A)**. | ✅ |
| T14 | ~~Summary-language defaults differ by entry path~~ | **RESOLVED (Band 0 slice 0B)**. | ✅ |
| T15 | ~~**Broad app invalidation and orchestration concentration**~~ | **RESOLVED (D44–D61/D85/D98–D114/D222–D228/D239)**. See D44, D61, D85, D98, D114, D222, D228, D239. | ✅ |
| T16 | ~~A generated custom summary structure can disappear from Meeting Detail after broad reload~~ | **RESOLVED (Band 2 slice 2E)**. See D25. | ✅ |
| T17 | ~~A cold recording never attaches live transcription after its model becomes ready~~ | **RESOLVED (D121)**. See D121. | ✅ |
| T18 | ~~Refined punctuation noise and model-authenticated but false summary sources survive into durable output~~ | **RESOLVED (D122/D172)**. See D122, D172. | ✅ |
| T19 | ~~A prolonged remote callback outage can leave an unattended microphone recording, while support export cannot compare channel shape~~ | **RESOLVED (D123)**. See D123. | ✅ |
| T20 | ~~A rejected optional Stop payload can strand already-finalized audio in a recording shell~~ | **RESOLVED in code (D127)**. See D127. | ✅ |
| T21 | ~~Mixed-language live translation can repeatedly ask for a source language, while incoming captions steal history scroll and blur too aggressively~~ | **RESOLVED in code (D128/D129)**. See D128, D129. | ✅ |
| T22 | ~~Automatic Refine can translate mixed speakers, live speaker bleed can duplicate rows, generated summaries can invent owners, and verified Whisper preparation looks like a repeated download~~ | **RESOLVED in code (D130–D132/D142)**. See D130, D132, D142. | ✅ |
| T23 | Live-lane accuracy has an executable challenger but no accepted winner | **PARTIAL (D355):** `bench-live` scores WER/CER against a reference and writes JSON evidence. A non-serving Nemotron 3.5 ASR Latin 1120 ms adapter now uses the exact pinned ten-artifact lean CoreML bundle, rejects unlisted optional model paths before load, shares immutable models, isolates per-stream state, projects stable-token deltas by index, requires English/Spanish hints, and fails closed on unsupported or malformed input/output. It is CLI-only; `ModelCatalog.recommended`, the app, recording, and residency composition still select Parakeet. No model download or Portavoz quality/resource result is claimed. | Run the exact bilingual live harness against Parakeet on owner-reviewed accents, code-switching, names, digits, latency, thermal load, and resident memory across supported physical Tahoe hosts. Keep Parakeet until that matrix wins within existing budgets and the owner accepts OpenMDW-1.1 redistribution/attribution obligations. |
| T24 | ~~Instant semantic recall has no explicit user-facing asset preparation control~~ | **RESOLVED in code (D332):** Intelligence Settings now inspects asset readiness without side effects and is the only product surface that can explicitly request Apple's OS-managed Latin assets. The process-scoped action passes resource admission, serializes competing requests, wakes background indexing only after readiness, and keeps exact FTS available through every state. A Tahoe 26.5 probe observed about 79 MiB RSS and a 301 MiB app-specific compiled cache; the UI truthfully says a few hundred MB rather than presenting that host observation as a universal download size. Ask, Library, launch, and maintenance still cannot download. | Physical clean-install disk deltas and runtime behavior on Sequoia and other Tahoe builds remain field evidence, not missing product code | ✅ |
| T25 | The resource-interference matrix has collectors but no accepted hardware baseline | D148/D149 define content-free workload intervals and the fail-closed 27-cell contract. D150/D152 provide isolated native Release collectors for all nine scenarios: idle, recording, Stop, Refine, Summary, Ask, standalone semantic indexing, recording plus indexing, and recording plus post-capture batch transcription. D398 makes candidate collection autonomous: its three recording cells use an explicitly receipted public real-time dual-channel signal through the production session, writers, live models, Stop, and concurrent schedulers, without TCC or user audio; a whole-process watchdog makes launch/interactive stalls finite. D399 makes repeated Refine evidence comparable on a previously unused host cache: one bounded unmeasured scratch-app process sequentially prepares verified Whisper and diarization runtimes before three still-independent measured processes. D400 versions the receipt to schema 4 and requires both p95/p50 above 1.25 and an absolute p95-minus-p50 delta of at least 100 ms before timing variability blocks; raw aggregates remain unchanged. D400 admits the exact `cc9d2e4` Stop and Ask-fusion sub-100-ms variance while D398's 133-second Refine spread remains unstable. D464 collects every comparable three-sample family contiguously so unrelated model-heavy families cannot change shared host cache or accelerator state between observations; it remains unqualified until a new exact candidate passes. First-ever Refine activation latency, disk cost, and UX remain unresolved. This proves product lifecycle interference, not physical capture, permissions, routes, acoustics, or first-use experience. D167 adds a threshold-free safety invariant for competing Whisper/MLX residency; D177–D181 make semantic backfill, existing-library sync, and whole-library backup yield with durable progress. D191 separately closes the deterministic synthetic three-hour continuity cell: a clean Release probe conserves 172,800,000 frames per channel through the production session/publication path, requires healthy CAFs and zero drift, and fences duration-dependent heap growth. It does not alter the 27-cell matrix or claim accelerated dirty-page pressure as real recording RAM. Other host-pressure, power, storage, concurrency, and scheduler outputs remain intentionally inactive. Model-heavy paths use verified Portavoz or already-installed Apple assets plus fixed public synthetic fixtures, but no multi-host baseline is accepted | Capture three stable runs per cell on 8 GB, 16 GB, and reference Macs; separately measure first-ever Refine activation and add real microphone/system TCC, real-time 90-minute dual-channel, Stop-under-pressure, resident-model, speaker/mic, device-route, and AirPods evidence; review and freeze the baseline before deriving numeric tiers, budgets, or TTLs |
| T26 | Whole-library Markdown backup relaunch recovery lacks real process-kill field evidence | **IMPLEMENTED in code through D180–D189:** capture-safe staging, lease-owned immutable sources, bounded destination identity, durable cursor-bound publication and typed failure outcomes, exact no-follow reconciliation, and strict stage adoption now converge in one fail-closed launch coordinator. It catalogs journals before cleanup, preserves every matching stage, refuses ambiguous/conflicting evidence, reconstructs filename and typed-result state, resumes strictly after the durable cursor, and abandons retryable adopted leases without deleting their source. Deterministic tests cover active continuation, completed-result reconstruction, ambiguity, conflict, capture suspension, malformed catalog protection, destination-setup failure, and terminal recovered-source cleanup without an implicit fresh export | Kill the app in the supported reservation-before-move, move-before-completion, checkpoint, failure-record, suspension, and completed-terminal windows against a scratch real destination; relaunch after each and retain content-free evidence that files are neither overwritten nor duplicated before closing the field claim |
| T27 | Ask benchmark authority exists, but no accepted comparable multi-host baseline or complete product-path quality run has been collected | D192 emits one content-free trace across current corpus readiness, expansion, lexical retrieval, query embedding, semantic scan, fusion, citation materialization, first evidence, first observable answer token, and completion. D193 pairs every passing Ask resource run with a strict native sidecar and aggregates per-stage/milestone wall and CPU p50/p95, corpus generation/checksum/readiness, and validated deterministic citation evidence across profiles. D194 adds the canonical 240-query public multilingual quality pack and fail-closed adapter-neutral evaluator. D195 adds a CLI-only adapter over the real product retrieval path with canonical transcript-revision provenance, but deliberately leaves answer evidence `notEvaluated`. D196 makes product Ask corpus-read-only, versions resource evidence to a preindexed schema-2 contract, and versions the production observation adapter so before/after evidence cannot mix silently. D197 extends that read-only boundary to Library, centralizes typed semantic readiness, and leaves the signal-driven supervisor as the sole product corpus writer. D198 fences every semantic batch by meeting, transcript revision, segment identity, and exact source text so concurrent correction or deletion cannot publish stale vectors. D199 fingerprints the concrete model, dimension, pooling pipeline, and vector schema beside every vector; reads require that active profile, while schema v17 and background maintenance reset incompatible derived rows to the `NULL` rebuild cursor without touching transcript or FTS data. D200 adds schema-v18 content-free source identity plus independent kind-wide lease, heartbeat, bounded retry, and one-shot retry/lease-expiry wakes while leaving `NULL` vectors as the sole progress cursor. Deterministic migration, duplicate-admission, partial-publication, pre-expiry relaunch, expired-owner recovery, bounded-failure, capture-denial, and exact-FTS tests pass without changing meeting lifecycle; the meeting-processing `.index` kind remains dormant. D201 moves deterministic bilingual exact retrieval ahead of optional generation, publishes lexical evidence while semantic augmentation continues, fences the fused set before answering, and makes Foundation Models expansion an evidence-empty fallback. Focused concurrency, telemetry, presentation, and cancellation tests pass, and scoped XCUITest coverage asserts the progressive UI phases. D202 defines a pure single-actor turn chunk candidate with ordered source provenance, per-source spoken language, stable membership identity, and correction-local delta invalidation, while deliberately leaving schema v18 and production segment retrieval unchanged. D203 adds disposable segment and speaker-turn quality adapters plus observation schema 2, which ranks by unit while retaining every ordered canonical source; repeated, unknown, unordered, cross-meeting, stale, and hard-negative member evidence now fails closed without changing product storage or retrieval. D204 keeps public-synthetic-v1 reproducible, adds a v2 corpus with two real same-actor turns per four-segment meeting, and emits one fail-closed paired comparison receipt bound to the same fixture, build, commit, schema-2 observations, exact adapter roles, canonical citations, and aggregate plus per-relationship retrieval parity. D205 adds the clean-source Release orchestrator, makes OS embedding downloads explicit and disabled in accepted pairs, and publishes all five private artifacts only after the complete run. D206 injects one read-only semantic-index query port into Ask and Library while retaining the shipped Accelerate exact adapter as the only product authority; no shadow candidate or engine dependency is composed yet. D207 adds a benchmark-only non-serving shadow decorator: exact control returns without awaiting the candidate, candidate failure cannot affect product results, and the closed comparison event exposes only aggregate agreement, timing, dimension, limit, and outcome fields—never queries, vectors, citation identifiers, transcript text, model names, paths, or raw errors. D208 routes optional benchmark execution through the existing capture-aware maintenance gate, admits one candidate with no backlog, emits payload-free policy/busy/capture skips, cancels active cooperative work when capture begins, and waits for cancellation before resuming. D209 binds the closed evidence identity to the candidate implementation itself, so a call site cannot mislabel which engine family produced an aggregate event. D210 lets derived engines return only ordered segment/revision identities and resolves them through current authoritative StorageKit citations, dropping stale, missing, duplicate, invalid, or deleted evidence before comparison. D211 selects stable sqlite-vec v0.1.9 exact full-scan as the first research engine and pins its official amalgamation archive for static-only vendoring; ANN alphas, dynamic loading, and USearch remain deferred. D212 vendors the immutable tagged C blob plus a deterministically rendered tagged header, compiles it only through the test-only CSQLiteVecResearch target, and proves one in-memory exact vec0 query. D213 adds a separate test-only SQLiteVecResearchKit whose disposable in-memory cosine ranker emits identity-only results through D210 and is characterized behind D207 aggregate comparison with deterministic corpus-order ties and cancellation signalling. D214 adds a test-only schema-1 exact-path harness over one synthetic 512-dimensional corpus, runs the real scratch-store Accelerate control and disposable sqlite-vec candidate at canonical 1k/10k/50k/100k scales, replaces the candidate's capped KNN query with an exact scalar full scan ordered by distance/source row, separates unlike build lifecycles from directly comparable alternating-order query timing, and emits only stdout host/configuration, byte/count, timing, and agreement aggregates. D215 adds a fail-closed one-host acceptance boundary: one clean unchanged commit must provide three exact-shaped observations per canonical scale from one supported Apple-Silicon Tahoe memory profile; duplicate keys, payload fields, copied observations, mixed hosts, invalid counts/configuration, and non-finite values are malformed, while missing scales, p95/p50 instability above 1.25, or top-hit/top-k-set divergence produce a complete blocked aggregate-only stdout receipt. D216 evolves that receipt to externally validated schema 2 and adds an ephemeral cross-host scorecard requiring one 8 GB, 16 GB, and reference receipt, coverage of both supported OS majors, one source commit/toolchain, and passing host evidence throughout; missing coverage, blocked evidence, or identity mismatch remains a blocked scorecard, while malformed or repeated-profile input produces none. D217 adds the final private retention boundary: one canonical passing scorecard and its three revalidated receipts can be published only after explicit scorecard-file digest and source-commit acknowledgement from the matching clean checkout; publication is owner-only, atomic, non-overwriting, repository-local only under an ignored path, and permanently marked research-only with no engine decision. D218 adds a test-only atomic sqlite-vec mutation primitive and a content-free Release harness for full rebuild plus add/update/delete batches of 1, 10, and 100 at the canonical exact scales; post-operation top-hit and top-k source identity must match the real scratch-store Accelerate control, while the unlike rebuild and mutation lifecycles stay explicitly separate. D219 adds a threshold-free one-host receipt over three observations per canonical scale: complete shape and top-hit/top-k-set parity become `review-required`, while missing coverage or agreement drift is blocked; timing distributions remain human-review inputs rather than an automatic performance verdict. D220 adds the detached, exactly recomputable cross-host review: one revalidated receipt per 8 GB, 16 GB, and reference profile must cover Tahoe and share source/toolchain identity; complete evidence remains `review-required`, blocked/missing/divergent evidence stays blocked, and no cross-engine ratio or threshold is derived. D221 adds the private retention gate: canonical D220 evidence requires its exact digest, sole source commit, all three receipts, and the fixed human acknowledgement; the retained envelope stays research-only with engine and performance decisions `not-evaluated`. No real mutation cross-host review or baseline has been retained yet. Product Ask and Library still compose exact control directly, and no product schema, writer, app composition, product-owned baseline, engine verdict, or user-visible candidate authority exists yet. Unaccepted development runs over all 240 public queries produced identical v1/v2 retrieval aggregates—Hit@1 0.5574, Recall@10 0.8638, MRR 0.6276, nDCG@10 0.6817, exact rank-one 0.5932, 16 hard-negative hits, and zero invalid/stale citations—so the preindexed path introduced no observed aggregate retrieval drift while the existing quality and answer gates remain blocked. A clean D204 preflight on the current host reached Apple's Natural Language runtime but both sandboxed and unrestricted attempts failed before observation with asset-download timeout plus host service error 141; no partial evidence was retained and this is a model/host readiness block, not candidate quality evidence. D384 now streams the current macOS 26 provider through bounded cumulative snapshots, so the token milestone is the first ApplicationKit-admitted nonempty snapshot; this still is not model-internal token timing. D315 adds the separately versioned deterministic answer judge (content-free observations; grounding, policy, and hard-negative citation metrics; prose quality explicitly notEvaluated) — the judge exists, but no accepted answer observations have been collected yet. D348 correction-fences every richer chunk candidate; D349 adds the bounded non-overlapping conversation-window candidate; D350 adds the fail-closed bilingual semantic-boundary proposal contract; D351 adds one CLI-only, language-partitioned Apple sentence-embedding candidate with dynamic fingerprinted identity, bounded one-pass boundary state, and no product composition; D352 makes equal-best-rank Ask evidence deterministic and requires three byte-identical fresh-process observations per role before a pair can publish. D353 adds a clean, owner-only, threshold-free construction/correction collector for all four retrieval-unit roles and proves the judged quality fixture has zero baseline semantic vector coverage because every complete turn is mixed-language. D354 keeps that quality fixture unchanged, adds a separate canonical 60-meeting/480-source resource fixture with 120 homogeneous English and 120 homogeneous Spanish turns, warms and validates both language-specific vector paths outside schema-2 resource samples, and blocks incomplete vector coverage; a complete one-host receipt remains only `review-required`. The first D351 diagnostic pair remains blocked by 39 additional hard-negative hits plus code-switched and same-language relationship regressions, and no accepted quality, resource, correction-cost, private-corpus, or cross-host verdict exists | Install/verify Apple's Latin contextual embedding assets outside measurement, then collect paired segment/speaker-turn and conversation-window scorecards from one clean committed Release build before any production selection. Run the exact committed schema-2 D354 collector, review rather than auto-pass its complete bilingual construction/correction matrix, and retain physical Sequoia, independent Tahoe, private-corpus, and multi-host coverage as separate gates; do not treat aggregate gains, deterministic mechanics, prepared-runtime footprint, one current-host live vector smoke, or provisional thresholds as model proof. Collect one passing schema-2 D215 receipt in fresh Release processes for every required memory profile, covering both supported OS majors, then run the D216 comparator, review its passing canonical scorecard, and use the D217 digest/source gate before retaining the private research baseline; do not treat synthetic scorecards, one current-host smoke, or one receipt as accepted evidence. Separately collect one D219 mutation receipt per required profile with both OS majors represented, run D220, conduct explicit human timing review, and use the D221 digest/source/acknowledgement gate for private retention; `review-required` remains neither a performance pass nor an engine verdict. Require segment-parity-or-better multilingual quality, latency, memory, disk, and correction cost before any product schema or app wiring. Capture real process-kill/relaunch field evidence for semantic maintenance without claiming the deterministic recovery proof as host evidence. Add a separately versioned answer observation/judge and an untracked private anonymized pack; run the clean schema-2 Release matrix on supported memory profiles; compare historical v1/v2 retrieval without claiming cross-schema latency parity; accept only stable comparable evidence; reconcile historical semantic measurements; require both quality packs to pass before further retrieval/index changes |
| T28 | Transcript corrections do not yet reach every search/intelligence surface | **PARTIAL (D225/D229–D235)**: Meeting Detail composes current-revision text, speaker, split, explicit adjacent merge, and suppress corrections over immutable accepted evidence; derived artifacts are fenced by effective correction lineage; Markdown, PDF, SRT, WebVTT, CLI, and Gist share one composed projection with original timing; private sync converges compatible histories and fences conflicts. **PARTIAL (D313)**: an active `replaceText` correction serves its corrected text through the per-segment `segmentCorrectedText` FTS projection (v33, transactionally refreshed and backfilled on upgrade), a speaker-only correction no longer hides its line from search, and MCP appends the frozen-prefix `portavoz-reading/2` tools (`get_transcript_v2` composed and fail-closed, `get_summary_v2`/`get_action_items_v2` with correction provenance). **PARTIAL (D329/D330)**: meeting-level Spotlight and semantic search use correction/revision-fenced replacement text, accepted-only semantic search keeps its fast path, and restore reuses the cached accepted vector. **PARTIAL (D331)**: stale Apuntador cards offer one explicit whole-snapshot corrected refresh with immutable accepted evidence. **IMPLEMENTED IN CODE (D334)**: schema v38 gives every active split part its part UUID and every merge its correction UUID as a shared lexical/semantic/Spotlight result identity, preserves ordered accepted source IDs, keeps suppress absent, and restores accepted rows/vectors on undo; correction refresh/backfill and stale semantic publication fail closed. Correction writes still start no model work. **Still open:** correction-heavy semantic latency/memory and physical Tahoe asset, cold-recovery, and Core Spotlight field behavior are not proven. | Collect correction-heavy semantic latency/memory plus real Tahoe search, Spotlight, cold-recovery, and asset evidence before claiming universal readiness |
| T29 | Commitment confirmation and global Radar exist, but candidate admission and cross-surface continuity remain open | **PARTIAL (D236–D269)**: schemas v20–v24 store only explicitly confirmed continuity with exact source evidence and append-only lifecycle; Meeting Detail presents an evidence-first bilingual review inbox; the Library-global Radar filters confirmed work, exposes bounded source/history, and measured p95 4.25/25.27 ms at 1k/10k against a 100 ms budget; content-free reminders schedule, snooze, and clear without moving commitment truth; a private advisory 90-day scorecard reports field quality. **Still open:** the strict 48-case multilingual benchmark selected **no** candidate engine; one dirty-head smoke produced six explanation-supported false suggestions, 0.777778 link precision, and 0.666667 abstention accuracy, which is not an accepted baseline; no accepted quality floor, link-confirmation UI, or chronology presentation invokes the link path; the continuity envelope and review feedback remain outside bundles, CloudKit, CLI, and MCP | Collect an untracked anonymized real-meeting pack, run the clean-head local-profile matrix, explicitly review a similarity/abstention candidate, and invoke the D255 digest/source/candidate gate before exposing suggestions. Then add explicit link confirmation UI and honest first-promised/last-discussed chronology. Define library-global sync/export contracts separately. Model-inferred owner/deadline values must remain suggestions until the user confirms them |

| T30 | Meeting Memory Graph serves all six source-backed jobs within the relational budget; all six exact query surfaces are released, while broader adoption and field evidence remain open | **PARTIAL (D270–D286/D308–D314/D360–D368):** the deterministic 36-case public-synthetic corpus defines six longitudinal jobs; schemas v25–v32 hold explicit topic, decision, commitment-change, question, blocker, and decision-topic authority beside a disposable relational graph. All six adapters cross public product boundaries, exact filters apply before limits, and typed synthesis reserves transcript rank. Meeting Detail ships exact decision confirmation plus independent topic-link withdrawal. At 10k meetings all six reads measured 2.3–76.1 ms p95 against 250 ms; recursive probes stayed under 6 ms, and a full rebuild fell from 17.6 minutes to 27.2 seconds. D360 makes same-generation profile re-admission deterministic without inventing authority. D361 ships **By person** in full Ask: a bounded canonical-person catalogue, exact user-selected `PersonID`, at most 100 validated current commitment facts, and exact evidence navigation without Foundation Models or identity guessing. D362 adds **By topic**: a bounded alias-aware SQLite catalogue resolves merged aliases to one live root, the user selects its exact `TopicID`, and `LoadDecisionHistory` returns at most 100 synthesis-validated current confirmed decisions with exact evidence. D363 adds **First confirmed discussion** inside that exact topic surface: `LoadTopicFirstDiscussion` returns one complete topic-to-meeting fact with one exact current source, and presentation rejects partial pages or mismatched identity/time evidence. D364 adds **Decision changes** to the same exact topic selector: `LoadDecisionConflicts` returns at most 100 confirmed successor-to-replaced facts, and presentation requires distinct endpoints, at least two exact current sources, and the successor primary source before rendering both sides. D365 adds **Active blockers** to each validated current commitment: only that exact `CommitmentID` reaches `LoadCommitmentBlockers`, presentation accepts active source-backed facts for the same authoritative identity/title, preserves the blocker primary source, and generation-fences commitment changes. D366 adds **Changes since** to the exact topic surface: the user chooses one exact live meeting from the bounded protected catalogue, only its `MeetingID` reaches `LoadChangeSince`, and topic/anchor/job/generation fences protect strict shared relationship evidence. **All six dedicated exact graph surfaces are released.** D367 adds content-free local timing spans for their closed job and terminal-outcome taxonomy without identities, text, evidence, counts, reasons, errors, persistence, or network egress. D368 adds a reproducible content-free product-path collector: one clean isolated Release app runs all six use cases over the disposable public fixture, at least three fresh processes become a strict exact-commit receipt, and unready hosts or lifecycle/schema drift fail closed. **Still open:** one local Tahoe receipt does not establish an accepted latency policy or Sequoia/cross-hardware coverage; ordinary free-form Ask, command palette, CLI, MCP, and meeting briefs remain transcript-only; private owner-reviewed evidence, sync/export, accepted supported-host timing receipts, and physical VoiceOver/Tahoe validation remain absent. | Keep SQLite and the exact adapters. Keep explicit identity selection and refusal preferable to guessing before any natural-language inference. Collect comparable receipts on the explicit Tahoe and hardware matrix before accepting any budget, and collect private owner-reviewed evidence before broader graph-answer claims. Define sync/export and CLI/MCP contracts separately; do not add another graph engine or rebuild adapter without evidence. |
| T31 | ~~Strict lint is configured but the current local branch is red~~ | **RESOLVED (Aug 9, 2026):** cohesive owner splits removed all 20 audited first-party violations without blanket suppressions; strict SwiftLint is clean across 636 production Swift files. | ✅ |
| T32 | ~~Database-open failure still terminates the app at launch~~ | **RESOLVED in code (D319):** `AppServices` now throws and opens the authority before constructing any other process owner. A root launch state keeps normal UI and background work absent on failure, offers retry, exports content-free mode-`0600` diagnostics, and creates a `quick_check`-verified read-only SQLite recovery copy through hidden mode-`0700` staging without overwriting, mutating, migrating, deleting, or silently recreating the source. Deterministic tests cover corrupt/missing sources, privacy, permissions, non-overwrite, retry, and source parity; bilingual XCUITest exercises the real disposable recovery journey. Automatic repair or restore-over-authority remains deliberately excluded. | ✅ |
| T33 | ~~Unreadable or concurrently mutated encrypted voice identity can be hidden, overwritten, or split from its key~~ | **RESOLVED in code (D357–D358):** existing ciphertext forbids replacement-key creation; missing/corrupt keys and unreadable/authentication/decoding failures propagate before every save, remember, or remove; AES-GCM serialization is guarded; Settings keeps Retry plus explicit destructive reset visible; and one no-follow mode-`0600` BSD sidecar lease now serializes each complete ciphertext/Keychain transaction across store values and cooperating D358-capable stable/Dev/CLI processes. Deterministic contention tests preserve both concurrent gallery additions and prevent save/delete from stranding ciphertext. A temporary-store-only unavailable fixture and real-app XCUITest cover both stores without touching host biometric state. The advisory lock cannot constrain a still-running pre-D358 binary; a real Keychain-reset journey, abrupt multi-process termination, mixed-version exclusion, and physical VoiceOver remain field evidence, not data-recovery promises. | ✅ |
| T34 | Live vocabulary remains limited | **PARTIAL (Dec 2026; dictation part NOT APPLICABLE, D640).** Live captions never apply a script filter. Post-capture, Stop, Whisper Refine, and audio import now run `VocabularyNormalizer` (0-shot casing, split compounds, spoken dot terms, and safe EN/ES phonetic matching ported from Secreteo) alongside `VocabularyCorrectionMatcher`, preserve pre-rewrite `segment.rawText` (schema v73), and support typed `GlossaryEntry` roles (`.term`, `.person`, `.organization`, `.product`, aliases, bounded note) across `g3` summary prompts and `SpeakerNameProposals` exclusion guards. Default live Parakeet still never reads `hints.vocabulary`: both `parakeet-ctc-110m` (Spanish call: rewrote ordinary Spanish words into English terms) and FluidAudio 0.18.7 TDT decode-time `setCustomVocabulary` (measured on 340 public clips: `es_419` 2.29% → 2.34% at `boost=3.0` / 2.45% default, `en_us` 5.07% → 5.00% / 5.10%, `spanglish_dev_synth` 30.78% → 33.33% / 35.10% due to single-token greedy insertions despite higher term recall) fail the bilingual zero-regression gate. | Keep both CTC boosting and TDT single-token decode-time boosting off by default until a multilingual trie/beam-search mechanism passes Spanish and code-switching zero-regression gates. Optional UI affordance to inspect/revert `rawText` remains follow-up work. |
| T35 | Reviewed speech-engine updates require qualification | **PARTIAL (D559, D569, D642, D692).** Temporary fork retired: `Package.swift` is back on official `FluidInference/FluidAudio` `exact: "0.18.5"` (`84f3724aa6fd7b53cb90360270acdf0276665fb4`) now that `#1035`, `#1164`, and `#1165` are all in the tagged release. Unused TTS/NeMo stay excluded with Swift 6.2 `traits: ["Diarizer"]`. D539 remains historical evidence for 0.15.8. Models, 256-dim WeSpeaker `voice-gallery.enc` embeddings, clustering threshold (0.45), and deployment floors are unchanged. | Run the matched live/batch ES/mixed, field-phrase and AMI evidence on the 0.18.5 pin (see "Upstream FluidAudio 0.18.5 awaits matched field evidence"); until then 0.18.5 is pinned, not qualified. Qualify each future tagged release explicitly (`exact:` pin only, never a rolling branch). Evaluate newer diarization embedding models (e.g. CAM++ `_v2`) and `exclusiveSegments` separately only with an explicit `voice-gallery.enc` compatibility/migration plan so remembered voices are never silently broken. |
| T36 | ~~FluidAudio's macOS 14 diarizer advisory is unqualified on the deployment floor~~ | **NOT APPLICABLE (D599, D722).** The deployment floor is macOS 15, so the upstream macOS 14 BNNS diarizer crash cannot reach a supported Mac. | — |
| T37 | Silero voice activity serves batch Whisper, not live meetings | **PARTIAL (D548, D562, D563, D568, D603):** Refine and audio import decode only Silero speech windows (D603). a small MIT Core ML bundle is pinned by exact artifact hashes and a session-scoped TranscriptionKit adapter reaches FluidAudio's real 4,096-sample VAD inference after a verified local load. Missing model, PCM discontinuity, cancellation and concurrent producers fail closed. No app path consumes the streaming adapter since the dictation speech gate left in 2.0 (D640); no meeting talk-time, meeting transcript gate or silence-based Stop is changed. | Add explicit consented model preparation and resource admission, then connect only off-callback bounded audio feeds. Qualify EN/ES speech and silence, small packets, device changes, drop/timeout/cancel, RAM/CPU/ANE contention, and full real-app journeys before any opt-in countdown or meeting metric replaces existing behavior. |
| T38 | ~~Parakeet Ultra is the dictation default on one speaker's field evidence~~ | **NOT APPLICABLE (D640, Nov 2026).** Portavoz 2.0 deleted Parakeet Ultra with dictation; the catalog pins only v3 and meetings never ran Ultra. The comparison evidence moves with dictation to Secreteo. | — |
| T39 | ~~Pre-Tahoe fallback code outlives the macOS 26 floor~~ | **SUPERSEDED (D722, Dec 2026):** the floor is macOS 15 again, and the "requires macOS 26" capability state, its Sequoia copy and `-simulate-sequoia-capabilities` are back; the macOS 14 fallbacks stay removed. **Was RESOLVED in code (D599, Oct 2026).** The macOS 15 and older availability checks, their fallback branches (macOS 14 scroll bridge, Spotlight document index, legacy AAC export completion, the "requires macOS 26" capability state and its copy), the `-simulate-sequoia-capabilities` argument and their tests are gone; the iOS floor is 26. A Mac without Apple Intelligence keeps every fallback, exercised by `-simulate-no-apple-intelligence`. | — |
| T40 | ~~Ask over dictations finds other-language dictations but few same-language paraphrases~~ | **NOT APPLICABLE (D640, Nov 2026).** Ask no longer reads the dictation history, and its search benchmark and public corpus are gone. | — |
| T41 | Automatic voice naming uses uncalibrated thresholds | **PARTIAL (D611, D694, D706, Dec 2026).** With **Name speakers automatically by voice** on, a remembered voice names a speaker after capture, before the summary, at distance 0.35 or less, a 0.10 lead over any other remembered name, and 10 seconds of remote speech, with one Undo. The values were chosen from the clustering yardstick, not from field matches. Numeric-only logs record shown, accepted and auto-assigned distances; an Undo is logged only by source (`speaker-naming`), without its distance. The calendar one-to-one rule and transcript suggestions have no field undo rate yet. | Collect the logged distances and per-source undo counts across real meetings and adjust the bar so undone names stay rare before widening it. |
| T42 | Mid-sentence speaker flips on short fragments are not smoothed | **OPEN (Dec 2026).** Absorbing a turn under one second between two turns of the same voice has nothing to work on: FluidAudio drops turns under 1.0 s before they reach Portavoz (the shortest of 499 turns over three AMI meetings lasts 1.012 s). Its per-turn confidence does not separate turns given to the wrong voice either (AUC 0.46, 0.35 and 0.36 on those meetings). | Lowering FluidAudio's minimum turn length needs its own calibration against labelled audio, DER included, before any smoothing is added. |

- **RESOLVED (D314, Aug 7 2026) — graph rebuild-from-zero was superlinear.**
  The per-scope rebuild used to load every live topic row to resolve family
  roots (`liveTopicRecords`) once per topic/decision scope — 17.6 minutes /
  48.9 edges/s at 10k meetings vs 414 at 1k. Family resolution now runs as
  two recursive CTEs (`topicFamilyRootID`, `topicFamilyMemberIDs`) inside the
  scope's own transaction: 1 892.9 edges/s and 27.2 s at 10k (38.7×),
  near-linear against 2 766 edges/s at 1k, with query lanes still inside the
  250 ms budget. Evidence:
  docs/evidence/meeting-memory-graph-rebuild-20260807.json.

### Capture memory and physical-route boundary

Checked PCM geometry now rejects nonfinite rates/clocks, unrepresentable native
frame counts and arithmetic overflow through a typed channel error; failed
producers retire once without stopping their healthy peer (D478). Native PCM
views now also validate every declared plane and honor interleaved frame stride;
malformed views reject before sample access, and uninspectable external audio
is not mislabeled silent (D479). This closes a
source-level numeric-trap risk, not a reproduced hardware crash. Normal route-gap
padding and accepted CAF frames are characterized without weakening conservation.
D482 replaces whole-gap allocations and the unbounded queue with bounded native
admission, a fixed packet ring, and symbolic pull expansion. Typed per-channel
evidence survives Stop independently of processing. Physical route changes,
long suspension, slow native disks, Tahoe hardware and the existing
resource-variance admission remain open evidence gates.

### Current Ask retrieval attribution boundary

A fresh, clean committed Release pair on September 5, 2026 used the unchanged
240-query public-synthetic-v2 fixture, installed Apple assets only, and three
byte-identical fresh-process observations per role. Segment retrieval measured
Hit@1 0.5149, Recall@10 0.8596, MRR 0.6001, nDCG@10 0.6600, and 45 hard-negative
hits. Speaker-turn retrieval measured 0.7234, 0.9234, 0.8005, 0.8311, and 86
hard-negative hits respectively. Both had zero invalid/stale citations. The
comparison remains blocked: aggregate gains accompany 41 additional hard
negatives and relationship regressions. Generated answers were not evaluated;
null answer metrics are not measured zero-percent factuality.

The new non-serving stage diagnostic exposes actual provider/profile, prepared
row/vector coverage, lexical/fused evidence, and raw ordered semantic variants.
It closes an observability gap, not the quality gap in T27. Do not choose a new
embedding model or wider chunk from aggregate gains alone. First collect
source-bound stage evidence, locate cross-language/code-switch/hard-negative
losses, then validate any bounded ranking or model proposal against the same
quality and resource gates. Historical pairs without matched profile/coverage
must not be called current regressions. Physical Tahoe, private-corpus,
resource stability, correction-cost and field usefulness remain separate gates.

Stage attribution subsequently measured segment lexical Hit@1 0.8340 versus
fused 0.5149, despite complete finite/nonzero index coverage and successful
semantic scans. All 240 canonical questions contain literal hyphen-number
references, so this corpus alone cannot justify a general ranking claim. The
original-query semantic cross-language slices had zero recall for this installed
Latin profile; that is not a measurement of the merged translated variants.

A bounded literal-reference lead experiment improved canonical segment Hit@1
to 0.7957 and Recall@10 to 0.9021, retaining 45 hard-negative hits: 66 first-rank
gains, no first-rank losses, and no per-query recall, reciprocal-rank, nDCG or
hard-negative regressions. Broader speaker turns were unchanged. A separately
frozen 24-question natural/spoken-reference diagnostic improved one first-ranked
result per role without measured per-query regressions; segment Hit@1 remained
only 0.5909, Recall@10 0.8182, with 17 hard-negative hits. Each role/corpus used
three identical fresh-process diagnostics and installed assets without download.
These development measurements justify only the narrow reference correction,
not general bilingual, spoken-reference, current-ownership, or answer quality.
The small corpus cannot replace the unchanged canonical distribution/floors;
source contradictions and real-corpus usefulness remain unresolved.

Model screening on the same date is not provider selection. The original
[Multilingual E5 Small card](https://huggingface.co/intfloat/multilingual-e5-small)
requires different query/document prefixes even for non-English retrieval.
Our `SemanticTextEmbedding.vectors(for:)` port does not currently express that
purpose. A future asymmetric encoder therefore needs an explicit, tested
encoding-role contract plus pinned tokenizer, pooling, truncation and
normalization semantics; swapping weights alone is not equivalent retrieval.
No new model has been downloaded, integrated or qualified by this diagnostic.

## Findings from the 1.0 integration review (Sep 2026)

An independent multi-module review of the integration PR produced findings in
five areas. The confirmed defects were fixed under D497; each remaining entry
was then verified against the real code and either closed in its own reviewed
slice (D499, D501, D502, D503) or rejected with the test that contradicts it.
All eighteen are closed — every fix carries a test that fails without it.

| # | Finding | Resolution | Status |
|---|---|---|---|
| R1 | ~~A superseded diarization or transcription job is cancelled with no replacement~~ | **RESOLVED (Sep 2026, D501).** `PostCaptureProcessingError.inputSuperseded` now carries a replacement for every lane, so a drifted prediction costs a retry instead of the meeting's diarization or transcript | ✅ |
| R2 | ~~`installPublishedCapture` drops `transcriptRequiresRecovery`~~ | **RESOLVED (Sep 2026, D501).** The ladder gains its missing rung: when the finalized audio admits no recovery transcription the meeting is preserved as needs-attention with `transcription.recovery.unavailable`, never completed with partial captions | ✅ |
| R3 | ~~A CloudKit account switch leaves attempts fenced by cleared replays~~ | **RESOLVED (Sep 2026, D501).** Both the account switch and a non-blocking replacement reopen the attempt whose blocker is gone, in the shape `validateAttempts` accepts; the staged payload is untouched | ✅ |
| R4 | ~~Every sync commit re-reads and SHA-256s every staged payload~~ | **RESOLVED (Sep 2026, D502).** Validation is layered: a commit proves shape and field invariants with no filesystem access, and the full proof — every payload re-read and re-hashed, record system fields, engine-state blob — runs when the snapshot is loaded, where corruption is actually detectable | ✅ |
| R5 | ~~Seven graph read paths load the whole live `topic` table~~ | **RESOLVED (Sep 2026, D502).** The four paths that recomputed a family now call the existing recursive-CTE twins `topicFamilyRootID`/`topicFamilyMemberIDs`, and the two duplicated `…FamilyIDs` helpers are gone | ✅ |
| R6 | ~~Graph and person-commitment queries hydrate every admitted candidate~~ | **RESOLVED (Sep 2026, D502).** Both loops stop one fact past the page, which is all `hasMore` needs; the omitted counts describe what the page inspected | ✅ |
| R7 | ~~`MeetingStore+Exports` degrades every failure with `try?`~~ | **RESOLVED (Sep 2026, D502).** Only a `StorageError` degrades an optional payload to empty, exactly as the released contract intended; a database failure now reaches the caller instead of producing a quietly incomplete export | ✅ |
| R8 | ~~Meeting passages enter the RAG prompt unfenced~~ | **RESOLVED (Sep 2026, D502).** Each passage is `<passage id="N">`, XML-escaped with bracketed numbers neutralized, so transcript text cannot forge a passage boundary or a citation the answer parser would resolve | ✅ |
| R9 | ~~Live speaker relabeling is O(turns² × captions) on the main actor and republishes the whole caption array per turn~~ | **RESOLVED (Sep 2026, D503).** `SpeakerAttributor` resolves each segment through a sorted `TurnIndex` with a running maximum-end prefix and two binary searches, and `RecordingController` republishes only when `LiveSpeakerHints.changed(from:to:)` sees a real change | ✅ |
| R10 | ~~`ArchitectureDependencyTests` is a 13.5k-line source/doc grep~~ | **RESOLVED (Sep 2026, D503).** Split into eleven `ArchitectureDependencyTests+*.swift` families over a shared root; all 228 tests and every assertion moved unchanged, and repository hygiene now fails any test file over 2 400 lines. The policy assertions stay in XCTest by decision — they are the enforcement, they run in 14 s, and the checks that read other test files pin that a named UI journey still exists | ✅ |
| R11 | ~~`CapturePCMGeometry` resamples each buffer with no fractional phase carry, so a rate-mismatched replacement device drifts~~ | **RESOLVED (Sep 2026, D503).** `LinearResampler` carries the fractional phase and the last sample across buffers; `MicrophoneSource` and `ProcessTapSource` each own one under their delivery lock. `LinearResamplerTests` checks streamed shape and carry admission; native callback fixtures additionally cover unnotified rate changes, passthrough intervals and muted history (D510). Physical device continuity remains a field gate | ✅ |
| R12 | ~~A `StorageError` escaping the correction merge is not reported as `.correctionConflict`~~ | **NOT A GAP (Sep 2026).** Deliberate and tested: `testPendingRemoteCorrectionStorageFailureIsNotReportedAsUserConflict` pins that an invalid remote correction fails loudly, leaves local history untouched, and preserves the pending change rather than appearing as a convergence conflict the user must resolve. The mapping now says so in place. The real residual is the absence of a quarantine for an envelope that keeps failing | Quarantine a repeatedly failing envelope, without reclassifying it |
| R13 | ~~`migrateAudio`'s `skipping:` guard is never passed by production~~ | **RESOLVED (Sep 2026, D499).** `ManageRecordingStorage` does exist (in `SettingsResources.swift`) and refuses a move while capture is busy, but that phase is sampled once. The app now samples the live capture's audio directory again immediately before the first rename and passes it as `skipping:`, and the doc states that contract | ✅ |
| R14 | ~~Structural projection loads the whole transcript on every correction write~~ | **RESOLVED (Sep 2026, D499).** Stale rows are cleared before the refresh, so a history with no `.split`/`.merge` returns before the fetch; only those two kinds project rows | ✅ |
| R15 | ~~One user edit loads the full accepted transcript once per event inside a single write transaction~~ | **RESOLVED (Sep 2026, D503).** Corrections never write `segment`, so a batch reads the accepted transcript once per meeting and passes it to the otherwise unchanged validator; the single-event replica-merge path keeps its own read | ✅ |
| R16 | ~~Merge provenance order relied on undefined `GROUP_CONCAT` behaviour~~ | **RESOLVED (Sep 2026, D499).** `ORDER BY` inside an aggregate needs SQLite 3.44 and the deployment floor is older, so every lane now concatenates `ordinal:segmentID` and the decoder sorts by ordinal and rejects a missing, non-numeric or duplicated one | ✅ |
| R17 | ~~The accepted-lane scan predicate was written twice~~ | **RESOLVED (Sep 2026, D499).** One `acceptedSemanticScanBranchSQL` is interpolated into both scans | ✅ |
| R18 | ~~A migration backfill threw instead of degrading~~ | **RESOLVED (Sep 2026, D499).** The three backfill loops skip a meeting whose history the current policy rejects. The projection is disposable and is rebuilt on that meeting's next correction write, so one bad meeting can no longer leave the database unopenable | ✅ |

## Positioning gaps (against the competitive map)

- **OSS growth after publication**: distribution is solved; discoverability,
  adoption, and trust in a native Swift + FSL-1.1-MIT product remain ongoing work.
- **Watch companion**: the deferred experience needs the device, consent,
  transport, and field gates in [IOS.md](IOS.md). A speculative competitor
  launch date is not a release gate or proof that Portavoz would be first.
- **Semantic end-of-turn model tail**: the deterministic D138
  endpointer covers turn ends visible in the transcript (punctuation,
  interrogatives, owner mentions). pipecat smart-turn v3 (8.7 MB int8, BSD-2,
  ~12 ms, 23 languages, sha256-pinnable) would add intonation-only turn ends
  but ships ONNX-only; adoption is deliberately deferred until an official
  CoreML artifact exists or an onnxruntime dependency is justified on its own
  merits. Re-check the pipecat-ai/smart-turn-v3 repo when revisiting.
- **Public benchmarks**: reproducible latency, drift, DER, summary, refine,
  startup, FTS, semantic, long-audio waveform, large-library Spotlight, and
  memory evidence exists with distinct provenance and admission limits. Keep
  historical measurements separate from current candidate qualification. The
  public/synthetic bilingual quality authorities already exist; their judged
  results, per-language limits, hard negatives, and field transfer still need
  to support any published relevance or model-superiority claim.
- **Local ownership evidence**: demonstrate backup, export, restore, and archive
  access in Portavoz. The dated primary-source comparison in
  [PRODUCT.md](PRODUCT.md) distinguishes a plan's chat-history window from
  retention or export; neither establishes universal competitor lock-in.

## Pending field verification (requires the user, not code debt)

Implemented and tested features whose final criterion can be closed only with a real meeting:

Use the content-free procedure and exact admission checks in
[`FIELD-VALIDATION.md`](FIELD-VALIDATION.md) for callback recovery, AirPods
process-tap capture, cold live captions, live translation, post-capture Refine,
and Apuntador/name continuity. The collector rejects content-bearing additions
and never reads `/Applications/Portavoz.app`.

D147/D391/D392/D405 now turn the release subset into a machine-readable, fail-closed
29-cell scorecard. Candidate automation, reviewed integration/hosted CI,
signed distribution, production sync, real hardware, physical VoiceOver/Voice
Control, and user-field proofs must all describe the exact release identity.
The D405 producer and [`ASSISTIVE-VALIDATION.md`](ASSISTIVE-VALIDATION.md)
make the accessibility matrix finite and public-seed-only, but they do not
fabricate its trusted human observation. This automation does not close the
rows below. Missing real Tahoe
built-in and AirPods packages, callback recovery, long-call, model-cold,
assistive-technology, or mixed-language evidence remains a visible release
blocker rather than being inferred from deterministic tests.

D392's candidate receipt is intentionally narrower than those physical rows.
Its performance validator requires every scale/semantic/Spotlight result and
requires the exact waveform, Instruments, and manual/real-data set to remain
explicitly `not-measured`; its resource receipt describes only the actual host
that ran it. Those visible omissions and the other hardware profiles remain
work/evidence rather than being converted into a local PASS claim.

- **Recording with a 9B or larger MLX model active** (D167): peak memory during a real meeting has not been measured. The 4.5 GB live cap and the 45% and 55% memory limits come from model sizes, not from field data. Record at least 30 minutes with Balanced or larger active and Compact installed, and note peak memory, swap, dropped audio, and whether Apuntador and the live summary answered.
- **First recording on a clean install** (D535): the shipped 1.0.0 artifact quits with a resource-bundle trap when a fresh Homebrew install starts a recording, reproduced from the published app. The fix, its packaging normalization and the new payload gate are implemented and verified locally against two real packaged apps; confirming the repaired artifact on a second physical Mac remains field evidence.
- **Portavoz 1.1.0 Homebrew install on clean Sequoia** (D74/D535): `brew install --cask johnny4young/tap/portavoz` must install, launch and start one recording with the 1.1.0 public artifact on a Mac with no prior Portavoz receipt. The local v0.6.0 cask reproduction proved the outer DMG passed while the extracted app lacked a stapled ticket; the fixed release gate now rejects that state. Preserve `brew install --verbose --debug` output if any separate failure remains.
- **Production private sync** (D97/D116): configure `iCloud.app.portavoz.mac`, deploy the production CloudKit schema (including the encrypted `payloadAssetKey` field of `MeetingReplica`, before any release that writes it), and issue an unexpired Developer ID profile with the exact production CloudKit and macOS push capabilities. On two clean Macs using one iCloud account, prove explicit future-change opt-in, separately confirmed existing-library seed, bidirectional edits, encrypted tombstone propagation, restart/retry, silent-push wake, sign-out/in, a real account switch requiring fresh consent, pause, and remove-this-Mac without deleting local meetings or remote records. Record the actual destination's complete-protection and backup-exclusion capabilities and verify that unsupported metadata omits only the unavailable key while `0600`, durable verification, and atomic publication remain intact. Reproduce Homebrew extraction and renew the profile before expiry. Do not market sync as field-proven until this matrix passes.
- **Apuntador < 5 s** (D26/D72/D431): on physical Tahoe, a real meeting question must produce the bundled-detector card in < 5 s; also validate the "you were asked" detector (exact mention of your name → ping), question-only behavior when no answer engine exists, Tahoe on-device answers when Apple Intelligence is ready, and any explicitly configured BYOK general-knowledge answer with disclosure. Settings now exposes working offline detection on Sequoia without implying that the separate post-meeting refresh or on-device generated answers work there.
- **Call-safe raw capture (D125)**: on Tahoe, begin a call
  without Portavoz, confirm participant playback and the user's uplink, then
  start Portavoz without changing devices. Playback and uplink must sound
  identical while the Portavoz mic and system timelines both advance. Repeat
  through built-in speaker/mic and AirPods. Export content-free diagnostics
  before and after Refine.
- **System callback recovery (D120, field 21 Jul 2026)**: one real recording's system channel stopped advancing after 33:20 while microphone capture continued for more than two hours. In another real call, reproduce a complete callback stall and prove that Portavoz shows the remote-audio warning within about eight seconds, keeps microphone capture active, rebuilds the same process tap, resumes the same system timeline, and clears the warning after frames return. Deterministic source/session coverage is complete, and scoped XCUITest proves the prolonged-outage Stop exits capture into the explicit typed no-audio Retry when the fixture publishes no file; real Core Audio recovery and durable-file publication are not yet claimed.
- **Stop durability after rejected live payload (D127, field 22 Jul 2026)**: in the next real call, Stop must open the saved meeting without `recording.stop.snapshot.persistence.failed`. Export redacted diagnostics before Refine and prove both finalized channels, a non-recording lifecycle, and either the preserved live transcript or an explicit durable transcription job. The exhaustive transaction and launch-recovery regressions are complete; field closure is not yet claimed.
- **Mixed-language field integrity (D130–D132/D142, field 24–27 Jul 2026)**: in the next Spanish/English call, verify that an overlapping exact two-word or rolling-edge speaker copy produces one direct-system live row rather than alternating `Me`/`Them` copies, sequential acknowledgements remain separate, stable same-voice rows read as one paragraph, and unresolved generic `Them` rows remain separate. Stop must open a non-recording meeting, automatic Refine must preserve each turn's spoken language, and generated action owners must be cast labels/confirmed names or unassigned. Reinstall `Portavoz Dev.app` before one repeat and confirm Settings still reports the verified Whisper variant as downloaded; a checksum-only pass must say it is checking local files, and a percentage labeled download must correspond to missing/corrupt artifacts.
- **July 30 live-quality evidence (D172/D173/T23)**: an 8:55 real call reached
  `ready` with successful transcription, diarization, and summary jobs, but its
  redacted report showed a clipped 0 dBFS system channel, a weak −41.63 dBFS
  microphone RMS, only 2 microphone rows among 94 transcript rows, and three
  successful Apuntador generations within 29 seconds. Deterministic card
  admission now makes one source-turn lineage replace its earlier card and
  summary admission removes attribution-shaped decision/task copies. The
  persisted writer pass now exposes sustained system-channel ceiling evidence
  through a dismissible live warning without changing the call or recording.
  Live paragraph and talk-balance derivations now own fixed recent-work bounds
  while the complete admitted transcript remains available to Stop/recovery.
  Field validation remains open for live WER/CER, card usefulness,
  business-quality decisions/tasks, whether the warning appears on the next
  genuinely clipped call, and the upstream source of that clipping.
- **Clear playback quality (D144)**: after a built-in-speaker call with both
  system and microphone channels, compare `Clear playback` on and off over
  remote-only speech, local-only speech, and one overlapping turn. The clear
  mix must remove the delayed remote copy without clipping the user's turn.
  Repeat with a mic-only/in-person recording and confirm that no clear toggle
  or channel attenuation is applied. This validates listening quality only;
  the original files must remain byte-for-byte unchanged.
- **AirPods system-channel continuity** (C, field 13 Jul 2026, OPEN): two
  AirPods recordings produced mic-only evidence, including one digitally silent
  system channel. Silent-channel hallucinations are already rejected and
  automatic/app capture can tap recognized meeting processes before device
  routing. D125 additionally removes VPIO from meeting capture, eliminating one
  graph conflict. Repeat the D125 A/B with AirPods: if the process tap remains
  silent, preserve microphone mobility and report the hardware limitation
  rather than forcing the built-in mic.
- **Device change (D163)**: a July 30 real call confirmed that switching from
  built-in audio to AirPods no longer closed the app. The remaining field
  closure repeats built-in speaker/mic → AirPods → built-in and proves both
  microphone and system files continue on their original timelines with only
  bounded silence at each handoff. The repeated Jul 28–29
  `AVAudioEngineImpl::InstallTapOnNode` SIGABRT signature is covered by a fresh
  microphone graph plus generation-fenced route work, and process-tap
  Start/rebuild/Stop are serialized in code; reverse-route and dual-channel
  continuity remain the field gate.
- **Clear playback of dense turn-taking (D287, field 1–6 Aug 2026)**: six local
  crash reports over six days shared one signature — `MeetingAudioComposition`
  `.cleanMix` raising `-[AVScheduledAudioParameters _setRamp:]` and aborting
  the process the moment a meeting's playback was prepared. Replaying the real
  local library through the policy reproduced it exactly: 9 of 39 meetings
  carried 21 overlapping duck ramps, every one of them unopenable, and Refine
  could introduce the condition by rewriting turn timings. The pure schedule
  now reports zero violations across that same library and the boundary fails
  closed. The remaining field closure opens each previously affected meeting,
  plays across a merged rapid exchange, and confirms clear playback still
  quietens the microphone between distant turns; the deterministic tests prove
  the schedule's ordering invariant, not AVFoundation's acceptance of it.
- **Ask retrieval budget on a controlled host (D290/D291)**: every semantic
  scan measurement taken on 6 Aug 2026 — including the pre-change build at
  129.14 ms p95 — sits far above the 100 ms budget and the 92.85 ms committed
  26 Jul baseline for the identical 100k-segment, 512-dimension configuration.
  The runs were taken on a developer workstation with other applications
  running, and they disagree with themselves (one build measured three query
  variants faster than one, which is impossible), so the host's noise exceeds
  the effect being measured. D345 also proves that the tracked 90.22 and 92.85
  ms schema-1 artifacts are **not directly comparable**: both omit source,
  binary, embedding-profile, asset, fixture, query-pack, and stage identity,
  and the older artifact additionally omits toolchain identity. Their exact
  content-free reconciliation is retained at
  `docs/evidence/semantic-scale-history-reconciliation-20260813.json`; it has
  no performance or engine-decision authority. Use
  `scripts/run-semantic-control-baseline.sh` from one clean commit; it
  alternates three canonical and three diagnostic schema-2 matrices and
  publishes only validated aggregate receipts. D346 now supplies that current
  reference-host result from committed D345 source:
  all one-vector measured-query distributions were stable at every canonical
  scale, and the 100k aggregate wall/CPU p95 maxima were 73.921/74.503 ms under
  the 100 ms target. The separate three-vector diagnostic identity measured
  80.374/81.627 ms but has no budget authority. Corpus-seed variation remains
  visible and diagnostic; raw manifests were not retained. This closes the
  current Mac16,6/Tahoe control-budget uncertainty only. D347 now validates the
  three-profile contract on macOS 26 and truthfully retains the current 1/3
  result: the reference profile is present, while 8 GiB and 16 GiB evidence
  remain missing. Repeat the accepted control across those required profiles.
  Until then SEARCH-0b remains open for cross-host and private quality field
  evidence, and neither receipt authorizes chunk or engine selection.
- **Formal M3 DER**: correct the Speaker column of the draft RTTM in `~/Desktop/portavoz-verificacion/reunion-2026-07-07.md` → measure with `portavoz-cli der --file system.wav --reference <rttm corregido>`.
- **Translation pivot** (D25): regenerating a summary in another language must translate the existing snapshot (fast) instead of summarizing again; verify that it preserves structure and action items.
- **Cold live captions, translated captions, and reader ownership (D121/D128/D129/D320)**: release the idle speech models or use a clean install, start recording before Parakeet is ready, and prove captions begin automatically during the same call after verified preparation without an audio gap or memory growth. Separately on clean Tahoe onboarding, observe that First Listen stays in preparation without opening the microphone while Apple's speech asset is cold, begins capture only after readiness, and clears the system microphone indicator when Continue, Skip, or dismissal leaves the step; repeat the teardown on Sequoia, where captions are explicitly unavailable, and confirm ten start/leave cycles do not grow retained memory. Then use the "Translate → …" picker across Spanish and English speakers; prove same-language and uncertain short rows remain unchanged, a long still-growing opposite-language row gains a labeled translation before the next speaker, later growth refreshes that row, no source-language modal appears, target switching cannot restore stale output, pair download is deliberate, and unsupported/failure states are visible rather than silent. Scroll into caption history while new rows arrive: the position and sharp text must remain stable until the explicit Jump to live action.
- **Hybrid Library search (D143/D145)**: on Tahoe, confirm an
  unaccented query finds accented source text, common English/Spanish terms
  find the same meeting, and an exact hit remains first. After the Apple Latin
  embedding assets have been prepared through an explicit intelligence flow,
  search one paraphrase with no shared words and verify the appended semantic
  hit seeks to the correct timestamp. Repeat during recording and confirm only
  exact search runs and recording responsiveness does not regress.
- **Names from calendar**: event with attendees around a recording → "Sugerir nombres ✦" (requests calendar TCC).
- **Remembered-voice calibration (D105)**: build an explicit-consent private
  fixture with repeated clean clips for several remembered people plus
  same-gender and noisy-call negatives. Record nearest and runner-up cosine
  distances without persisting audio, then choose a threshold and minimum
  separation margin from false-accept/false-reject evidence. Until that matrix
  exists, `0.54` remains provisional and every result must remain an explicit
  suggestion rather than an inferred identity.
- **Confirmed person continuity (D86)**: name and explicitly remember a non-user speaker in one meeting, then confirm that the same normalized name in another meeting offers the existing person rather than linking automatically. Also verify that two distinct people with the same name remain selectable and that an accepted Refine keeps the name and link on the voice it finds again (D698) while a voice it split or merged asks again.
- **Real-model overview evidence quality (D87)**: generate summaries with Apple
  Foundation Models, MLX, and the configured Ollama model over a copied real
  meeting; verify that every visible source directly supports the overview,
  unsupported overviews show no source rather than a weak one, and Refine turns
  the prior links stale before the regenerated summary installs fresh links.
- **Real-model Apuntador evidence quality (D91)**: on a copied real meeting,
  verify that every detected question keeps its exact spoken turn, every
  context answer exposes only the transcript passages named by exact local-RAG
  citations, and those passages directly support the answer. Knowledge answers
  and directed pings must expose no invented answer source. After Refine, old
  card evidence must resolve stale until the refreshed Apuntador snapshot
  installs sources for the accepted transcript revision.
- **Resident pre-meeting brief shell (D322)**: deterministic bilingual
  XCUITest mounts the exact production menu-bar content and model in a
  disposable app window, but it cannot claim the SystemUIServer-owned status
  item or real EventKit/TCC behavior. On Tahoe, with Calendar
  full access already granted, open the actual menu-bar panel and prove it does
  not prompt; review/confirm one exact event brief; change or remove that event
  before a second confirmation and require a stale refusal; dismiss a third
  offer and prove it stays absent after relaunch; then inspect the content-free
  receipt in Skills Settings. Repeat once after a full calendar sync because
  EventKit identifiers may disappear or change. No title/time fallback is
  acceptable.
- **Reminder Draft system boundary (D323)**: deterministic bilingual XCUITest
  drives the production Radar, model, permission action, exact target preview,
  ExecuteSkill path, and durable receipts through a disposable in-memory
  platform; it deliberately does not touch host TCC or Reminders. On
  Tahoe, deny and grant Reminders full access from a clean TCC
  state, verify the prompt uses the localized purpose string, confirm that the
  displayed default list receives exactly one reminder with the approved title
  and due date, then rename/remove that list and revoke access before separate
  confirmations to require visible fail-closed recovery with no fallback or
  duplicate. Inject or observe a save error and verify the UI reports an
  unverified outcome, then check the target list before any retry. Repeat after
  relaunch and after changing the system default list.
- **Review-first email composer (D327)**: deterministic bilingual XCUITest uses
  an inert disposable opener so it cannot launch the host email client or prove
  AppKit's system-owned composer. On physical Tahoe Dev builds,
  select one copied/test meeting, review the exact subject and body plus the
  no-recipient/sync disclosure, confirm, and require the configured default
  email client to open a draft with no recipients and byte-for-byte approved
  text. Close it without sending and verify Portavoz records only the
  content-free handoff receipt and retires only that offer. Repeat once with a
  different default client if available, and with composition unavailable to
  require a visible recoverable failure rather than a success claim. Never use
  the notarized release app or a real private meeting for this proof.
- **Review-first Secret Gist and real export (D328/D69)**: deterministic
  bilingual XCUITest executes the canonical renderer, Gist request codec,
  egress metadata, durable Skill/privacy receipts, and provider-shaped success
  through a disposable gateway, but never reads the host token or reaches
  GitHub. On physical Tahoe Dev builds, configure a test-only token
  and copied/test meeting, verify the complete Markdown/filename/host/audience
  preview, publish once, and require one secret Gist with byte-for-byte content,
  a working returned URL, one Skill success, and one matching privacy event.
  Repeat with a missing token (known retryable before claim), a revoked token,
  offline transport, and an interrupted/late response; every post-attempt
  failure must say outcome unknown, retire the offer, and require inspecting
  GitHub before any manual retry. Then exercise `export --gist` and
  `issues --github/--linear` with test repositories. Never use the notarized
  release app, production credentials, or a real private meeting for this proof.
- **Review-first GitHub issue Skill (D434/D69)**: deterministic bilingual
  XCUITest uses the public seed action item and disposable provider-shaped
  response to prove canonical repository entry, exact title/body/citations,
  disclosed egress, one Skill receipt, and one matching privacy event without
  reading Keychain or reaching GitHub. On physical Tahoe Dev builds,
  use a copied/test meeting, test-only fine-grained token, and disposable test
  repository. Review one pending item, publish once, and require byte-for-byte
  title/body, exact cited evidence, a working URL in that same repository, one
  Skill success, and one privacy event. Repeat with invalid repository input,
  missing and revoked tokens, offline and slow transport, a provider error,
  corrupt or mismatched response URL, interruption, relaunch, and a late
  ambiguous response. Every post-attempt uncertainty must remain terminal
  outcome unknown; inspect the test repository before any deliberate retry.
  Never use the notarized release app, production credentials/repositories, or
  a real private meeting for this proof.
- **Summary fingerprint drift (D288)**: two of 47 real local meetings had their
  only automatic summary job cancelled as `processing.input.superseded` seconds
  after capture, with no transcript correction in their history. Recomputing
  each enqueued fingerprint from the frozen durable rows failed across every
  combination of segment order, output language, glossary, provider, and
  transcript revision, while the same reconstruction reproduced a succeeded
  meeting's fingerprint exactly. **The drifting input is still unidentified.**
  D288 makes the repair independent of that cause — the worker replaces the
  attempt with one bound to what it durably read, and the app says so when the
  bounded replacement is spent — and removes one proven contributor by giving
  the projection a total order. Both affected meetings are bilingual with
  `meeting.language` NULL; the succeeded control is homogeneous `en`. Field
  work: capture a fresh occurrence with the replacement in place and record
  whether the replacement succeeds, which would localize the drift to the
  producing stage's prediction rather than to anything the worker reads.

## What are NOT gaps (deliberate decisions — do not "fix")

- No proprietary backend or accounts (D12: zero servers until demand is proven).
- No call capture on iOS (D11: impossible; in-person recorder + companion).
- No bot that joins the call (the entire native bot-free market avoids it; our capture is local).
- Diarization threshold at 0.45 (raising it breaks AMI; fragmentation is resolved post-clustering).
- XCTest instead of Swift Testing (D13, because of the build environment without full Xcode).
- Meeting Detail recomputing the transcript projection on playback ticks —
  checked, and it does not. `loadedBody` hoists the transcript, accepted, and
  structure projections into locals, and it never reads a player property, so
  Observation does not invalidate it as playback advances. The three other
  `transcriptContent` call sites are event handlers (evidence focus, pending
  seek, seek-and-play), each once per user action.
- Duplicate keys aborting `Dictionary(uniqueKeysWithValues:)` — all 66 sites
  were audited against their key sources; every one is unique by construction
  (a primary key, a `Set`, or `enumerated()`). The rule to keep is that a new
  site must state which of those three guarantees it relies on.

## Capture conservation qualification after bounded delivery

D482 bounds retained PCM/metadata and pull expansion and preserves typed capture
failure evidence independently of processing. It does not certify native
allocation/RSS, low-memory hardware, physical input/output route transitions,
disk pressure/partial native writes, or multi-hour drain latency. Symbolic
silence still costs proportional disk writes; rejected-frame evidence describes
only admission, not all later missing time. Legacy captures/sources remain
unknown. Keep Tahoe physical, accessibility and CloudKit field gates.

## Live decoder work and resource attribution

D484 supplies opt-in public-adapter counts and phase durations plus a separate
content-free host window. The previously observed recording CPU/Stop variance
remains unresolved until clean-build repeated measurements are inspected.
Public update counts are not internal prediction/failed-window counts; the
pinned backend keeps those and its input queue depth private. Equal input or
update counts alone cannot establish equal decoder work. Host CPU classes are
observational context, not exact phase attribution or a causal exemption.
Backend queue backpressure and exception-path cancellation draining remain
unverified risks, not newly reproduced product defects. Preserve the failed
receipt and unchanged stability thresholds; do not replace this gap with a
retry-until-green candidate or a synthetic unit-test claim.

### Multi-file audio import qualification

The Library now admits multiple audio files into the same SQLite job authority,
with app-owned serial supervision and a paged queue for progress, cancellation,
retry and explicit result navigation. Storage/native/controller tests cover
owner-fenced publication, preserved originals, cancellation, retry, and resuming
a published copy without its source. These are not model-quality measurements.

Real-app picker, pagination, cancellation and retry journeys are being qualified
with synthetic PCM and a scripted recognition adapter gated by both temporary
storage and its explicit fixture flag. Full hosted bilingual functional coverage
has passed, but per-case and aggregate timing budgets have not been qualified.
Native picker navigation, keyboard dispatch and accessibility queries before
admission remain part of those unchanged journey budgets; total case duration
is not an import-worker or ASR latency measurement. Consolidating queue queries
does not establish a processing speedup or resolve these timing findings.
Physical power loss, removable-volume TCC behavior and
real-model throughput remain separate evidence. Required Whisper recognition
is not replaced by live first-pass recovery; speaker preparation is optional
under D532.

A missing/changed original before copy publication leaves staged bytes intact
but cannot certify their source. Only published audio resumes without the original.
Purge and restore share native exclusion and fresh tombstone checks; filesystem
removal and SQLite purge are still not one crash-atomic transaction.

Native filesystem cancellation is cooperative, not a promise to interrupt a
kernel call waiting for filesystem access or an OS permission decision. An accepted cancellation
invalidates the file's durable publication authority immediately; the serial
supervisor still joins native cleanup before starting another attempt. File-lock
acquisition is nonblocking, but that does not make directory creation, bookmark
resolution or file I/O nonblocking. Physical permission/removable-volume behavior
remains separate from deterministic local-file tests.

Shared real-app fixtures now use the explicit D523 scratch owner, and import
fixtures retain its database/audio paths rather than assigning unowned temporary
destinations. Sources use that owner too. Actual import teardown assertions check
their removal after the app exits. Earlier full runs stopped by protected
runner-container access remain invalid; a later ownership repair does not
retroactively qualify them. Cumulative import qualification must retain the
original functional and timing budgets, native picker, relaunch and storage
assertions. A focused import success does not establish the separate compact
correction interaction recorded elsewhere in this document.

## Lightweight model memory: remaining measurements (D526)

The explicit memory profile bounds idle scheduler tasks and delegates runtime
release to existing active-use leases. It does not certify an application-wide
RSS ceiling or lower peak memory. Cold-start latency, allocator/ANE/Metal cache
behavior, mixed recording/refine/summary workloads, and physical 8-GiB hosts on
supported macOS versions still need measured evidence. Compact Whisper remains
an explicit disk-saving choice, not an automatically selected low-RAM engine;
its runtime advantage over Turbo is not established by download size or the
shared catalog RAM guidance. OS/external-provider model lifetimes are outside
this profile. Lightweight's 60-second speech and 30-second Whisper/MLX grace
windows are chosen to cover the Stop-to-post-capture handoff
and follow-up questions; they are not yet tuned from field idle-gap data.
These limits do not relax automated lifetime or privacy tests.

Earlier broad local UI runs exposed the former runner-container storage
boundary and an unexpected native interruption. Those failed invocations remain
unqualified; adopting the explicit shared-scratch owner and content-blind
interruption guard does not relabel them. The current memory-profile sources
still require a fresh full English gate and exact-head hosted evidence.
Focused Settings or installed-model lifetime observations cannot substitute for
that qualification or close the separate compact-reachability gap.

## Optional Apple Speech serving qualification

D554 makes the existing macOS 26 SpeechAnalyzer adapter selectable for fixed
English or Spanish live meeting captions. Default Parakeet,
macOS 14.4 support, audio-first meeting capture, and durable Parakeet recovery
remain unchanged. Read-only installed-asset checks, explicit download control,
range-safe provisional previews and channel-authoritative meeting callbacks
are covered by synthetic call-site and disposable app
tests. **Open:** no current matched bilingual Apple-vs-Parakeet corpus run,
real installed-asset cancellation/timeout receipt, native memory/thermal
profile, or physical Tahoe/assistive-technology qualification. The
current admission check does not cancel an OS asset download already in flight
when capture subsequently begins; that overlap needs a native lifecycle
receipt and any coordination mechanism proven from it. The historical
one-file M12 result is not that evidence. Do not change the default
engine or claim a general speed/accuracy improvement until those gates pass.


## Track clock alignment & discontinuity follow-ups (D725)

1. **Physical live-call & Bluetooth HFP field verification:** unit and stress tests cover shared `HostClock` alignment, generation fencing, bidirectional `48 ↔ 16/24 kHz` HFP transitions, per-callback jumps, live feed drop counts, and discontinuity splitting, but a real 10-minute two-party call plus mid-call AirPods HFP switch verified with `scripts/verify_drift.mjs` (target `< 50 ms` cumulative drift, `realAudio == 0` live feed drops) remains a physical hardware field gate.
2. **Echo/bleed during system padding:** while `.system` is padded with silence during a rebuild or outage, local speaker bleed into `.microphone` cannot be echo-cancelled against silent reference frames.
3. **Mixed-version sync peers:** `CaptureChannelReport.hasSameEvidence(as:)` intentionally excludes the new optional diagnostic fields (`sampleRate`, `alignmentPaddingFrames`, `discontinuities`, `discontinuitiesTruncated`). A Mac receiving a meeting from an older peer lacks discontinuity bounds for Refine; conversely, an older build receiving a new report with sub-500 ms rebuild padding evaluates its legacy `paddingFrames > 0` rule and may show `"Recording interrupted"`.
4. **Real clock-jump rate unmeasured (D726):** the `100 ms` jitter floor and `2.0 s` cumulative limit for `requiresAttention` come from synthetic cases, not field data; the steady-state `.clockJump` pad rate on long real calls is still to be measured.
5. **Separate non-goal tracked outside D725:** live process-list updates via `kAudioTapPropertyDescription` instead of full aggregate rebuilds when a call helper joins. (The `CaptureDeliveryBuffer.Limits.production` packet descriptor cap was raised to `4_096` in D726.)
6. **Discontinuity drop-count edge cases & offline persistence:** (a) a short real-timed segment that falls wholly inside a gap yet within `0.25 s` of the gap edge is dropped by `trimEdges == nil` (counted in `droppedWordCount`/`droppedSegmentCount`), whereas the same words inside a longer spanning segment survive via D727's `0.25 s` edge tolerance — observe real-world frequency via these drop counters before changing trim behavior; and (b) `ProcessPostCaptureJobs` does not persist a transcription `GenerationRun` (and `SupportDiagnosticsReport.GenerationEvidence` does not export `metricsJSON`), so post-capture drop counts are currently emitted only through the content-free `TranscriptProcessingDiagnostics` app logger: lines carry no meeting identity, and a retried or lease-expired job logs its counts again.

## Speech-tuned AAC benchmark follow-up (D731, D745)

1. **Expanded Spanish and mixed-language bitrate comparison:** the existing AAC gate in `docs/specs/08-quality.md` measured one English call (PASS) and one Spanish call (FAIL: `ΔWER = 2.87%`, `ΔDER = +31.8 pp`, 2 → 3 speakers) at 64 kbps mono AAC-LC against each uncompressed `.caf` output. Expand the benchmark to 5–10 Spanish and mixed-language calls comparing 64 kbps vs 96 kbps against human or high-confidence references before revisiting the 7-day safety window or target bitrate.

## Pinned model mirror failover

`model-links.yml` reports unreachable Hugging Face artifact URLs weekly, but downloads still depend on a single origin (`huggingface.co`). Adding HTTPS-only `fallbackBases: [URL]` failover (preserving SHA-256 and `sizeBytes` verification) belongs in the external `local-model-store` package (pinned at `0.1.3` in `Package.swift`), alongside hosting mirror copies for critical first-run models.

## Competitive-delta evaluations and unshipped follow-ups

Unshipped or unverified engineering follow-ups surfaced by the December 2026 competitive snapshots (`PRODUCT.md`):

1. **Local-only Granola file importer (unstarted):** `Sources/` currently contains no Granola importer (only architectural comments noting the note-enhancement pattern in `EnhanceMeetingNotes.swift`, `PromptFactory.swift`, and `EnhancedNote.swift`). A local-only file-based CSV/JSON importer (no OAuth, zero network calls, idempotent deduplication, ES/EN UTF-8) remains unstarted.
2. **Cohere Transcribe 2 Nano INT8 evaluation (gated on `FluidAudio 0.18.8`):** `Package.resolved` pins `FluidAudio 0.18.7` (`a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb`), and `ModelCatalog+CohereTranscribe2.swift` ships only the 17-artifact FP16 runtime (`4.3 GB` on disk, `16 GB+` RAM). Nano INT8 (`DecoderVariant.v5Int8`) requires paired ES/EN WER, RTF, RAM, and disk benchmarks against FP16 and Whisper `large-v3-turbo` before adding a `ModelDescriptor`; CJK punctuation and script consistency apply only if `CohereTranscribe2Engine` expands beyond ES/EN.
3. **Browser companion extension for Meet/Teams speaker names and chat (not planned without ADR):** `SECURITY.md` forbids Accessibility (`AXUIElement`) scraping. If user demand warrants browser participant names or meeting chat, only an explicit separate ADR for an opt-in, user-installed browser extension over an authenticated local bridge will be considered.
4. **LAN handoff Bonjour hostname privacy (design requirement):** Future zero-cloud iPhone ↔ Mac LAN handoff must advertise an opaque `Portavoz-<id>.local` mDNS hostname rather than `os.hostname()` or `Host.current().name`, backed by DHCP and non-`.local` resolution tests.
5. **On-open pre-meeting brief queueing (unevaluated UX):** `PreMeetingBriefOffers` currently targets resident menu-bar proposals and standing rules rather than auto-queueing briefs when a calendar event is opened.
6. **Active-call Core Audio mic enumeration check (unverified):** `AudioDeviceCatalog.inputDevices()` enumerates devices in-process without spawning helper binaries, but active FaceTime/Meet call field verification (confirming no 15 s `coreaudiod` dropouts) remains open.
7. **macOS 27.2 WhisperKit crash check (unverified):** `Package.resolved` pins `WhisperKit 1.1.1` (`1bbc57cb7fe6410248a685b1c5a3c6d56adc2ed4`). `WhisperEngine.loadPrepared(_:)` (`Sources/TranscriptionKit/WhisperEngine.swift:115-128`) tries `computeOptions: nil` first inside `AcceleratorFallback.run` and falls back to `.cpuOnly` only in `cpuFallback` (never unconditional `.cpuOnly`). Both primary and fallback load paths need smoke verification on macOS 27.2 when evaluating `WhisperKit 1.2.0` (#559) so load failures surface gracefully instead of crashing.
8. **Subtitle export UX defaults and optional reference-doc RAG (unstarted):** Evaluate `42`-character / `2`-line splitting, `min 833 ms` duration, and joining short same-speaker remarks for subtitle export work (#566), plus optional `EmbeddingGemma 2` ES/EN benchmarks for local reference-document RAG in Apuntador.
