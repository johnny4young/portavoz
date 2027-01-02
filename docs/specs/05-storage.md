# Spec 05 — Persistence (StorageKit)

Status: implemented and in production (the user's DB survived a real incident thanks to tombstones). Decisions: D4 (frozen contract), D19 (GRDB+FTS5), D36 (additive v6 durability foundation), D37 (provisional recording rollback), D38 (captured Unit of Work), D39 (durable job leases and idempotency), D40 (evidence-first launch recovery), D41 (atomic generated-artifact completion), D42 (process-scoped exact execution), D43 (atomic Stop handoff), D44 (application dependency ratchet), D45 (newest immutable detail snapshot), D46 (atomic imported aggregate), D47 (revision-fenced refined aggregate), D48/D49 (application-owned Stop/Start policy), D50 (application-owned launch reconciliation), D51 (complete bundle aggregate Unit of Work), D52 (read-consistent bundle export), D54 (scoped Library observations), D58/D59 (scoped Insights/Meeting Detail observations), D62–D67 (atomic summary, accepted Refine transcript, Apuntador-card provenance, and content-free destination scope), D70 (durable first-pass transcript recovery), D75 (immutable egress attempts and honest receipt coverage), D76 (atomic redacted support snapshot and bounded durable retry), D79 (measured scale gates before storage complexity), D80 (prefix-evidenced interruption scan), D81 (safe rank top-k and integration-owned lexical candidates), D82 (isolated semantic resource evidence), D83 (exact semantic adapter retained after budget pass), D86 (explicit canonical people and aliases), D87 (typed summary evidence), D88 (current claim feedback), D89 (position-typed decision evidence), D90 (identity-typed action-item evidence), D91 (role-separated Apuntador evidence), D92 (content-free generation-fenced meeting change journal), D93 (exact portable aggregate projection and replay), D99 (read-consistent whole-library Markdown backup), D103 (coherent terminal product workflows), D104 (ApplicationKit durable-workflow ownership), D115 (durable private-iCloud receipt disclosure), D122 (accepted Refine lexical integrity), D123 (content-free capture-shape diagnostics), D127 (audio-priority Stop and same-pass shell recovery), D179 (bounded idempotent existing-library sync checkpoints), D180 (capture-safe whole-library backup admission), D181 (staged whole-library backup checkpoints), D182 (crash-safe backup-stage ownership), D183 (process-local destination identity), D184 (durable publication evidence), D185 (strict staged-source adoption), D186 (durable source checkpoints), D187 (pending-publication reconciliation), D188 (durable typed failure outcomes), D189 (launch recovery stage preservation), D230 (typed immutable transcript-correction history), D231 (atomic focused correction batches), D232 (append-only structural correction commands), D233 (correction-aware derived-artifact invalidation and publication fences), D234 (correction replica convergence and conflict fencing), D237 (confirmed-only commitment continuity), D238 (source-bound commitment review feedback), D240 (typed commitment ownership), D241 (bounded commitment Radar read model), D242 (content-free Radar scale gate), D256 (append-only Radar lifecycle actions), D257 (durable local reminder delivery history), D258 (bounded reminder reconciliation and atomic schedule replacement), D265 (bounded generated-work review queue), D268 (immutable content-free commitment presentation evidence), D271 (explicit topic identity), D272 (explicit decision continuity), D273 (lease-fenced typed memory-graph projection), D274 (snapshot-consistent authoritative memory-timeline hydration), D275 (immutable commitment-event evidence), D276 (explicit topic-scoped question continuity), D277 (explicit decision-to-commitment blocker continuity), D278 (bounded source-backed blocker facts), D279 (canonical blocker product conformance), D280 (authoritative first-discussion serving and conformance), D281 (exact source-backed person commitments), D282 (alias ambiguity rejected before exact storage serving), D283 (Ask graph lane preserves exact storage queries), D284 (exact graph-query filter pushdown), D319 (read-only database-open recovery), D331 (correction-aware Apuntador publication), D362 (bounded confirmed-topic catalog), D373 (query-level exact-Skill receipt filtering), D374 (query-level rolling update-time filtering), D375 (bounded one-row continuation sentinel), D385 (global content-free local-Ask receipts), D386 (meeting-scoped three-lane FTS), D387 (content-free direct-Web receipts in schema v44), D389 (raw-note FTS in schema v45), D435 (closed standing-rule authority in schema v46), D436 (standing occurrence authority and local artifacts in schema v47), D455 (indexed live Meeting Detail ordering in schema v49), D672 (WAL pool and in-memory semantic pack).

D437 adds millisecond-canonical standing identity in schema v48.
D455 adds the canonical live Meeting Detail ordering index in schema v49.
D190 adds explicit intentional suspension for owner-leased processing jobs.
D198 adds exact source identity and compare-and-swap publication for semantic
embedding batches.
D199 adds compatibility-fingerprinted semantic vectors and fail-closed rebuilds
when the model or vector pipeline changes.
D200 adds content-free, independently leased scheduling for semantic
maintenance without changing meeting lifecycle or replacing the vector cursor.
D330 gives current corrected replacement text its own revision-fenced semantic
lane while retaining the immutable accepted vector for restore.
D334 gives split parts and merges stable structural result identities with
ordered accepted-source provenance across lexical, semantic, and Spotlight
reads; suppression intentionally has no result and restore reuses accepted
identity.
D385 adds schema v43's `globalDataEgressEvent`, a separate content-free
authority for cross-library operations that cannot honestly name one meeting.
It admits only `ask-answer-generation` to a provable local-device destination,
classified as `meeting-answer-material`, selected through
`summary-engine-settings`, with a nonempty provider and model. It deliberately
has no `meetingID`, payload, URL, path, question, transcript, prompt, or answer
column. Meeting-owned receipts remain in the v7 table and keep their foreign
key. A missing identity for any other operation still fails closed.
D386 adds no schema. `MeetingStore.search` accepts an optional exact meeting
identity and binds it independently inside the accepted, corrected, and
structural FTS subqueries before their rank limits. The Library query and its
BM25 ordering remain unchanged. Behavioral coverage seeds all three serving
lanes plus a foreign accepted hit and proves that neither scope can publish the
other meeting.
D387 advances `StorageSchema.version` to 44. The migration rebuilds
`globalDataEgressEvent` without changing its content-free columns: prior local
Ask rows keep their required model, while a direct Web attempt requires
`web-source-retrieval`, `public-web-source-request`, `explicit-web-ask`, a nil
model, and a scope matching its host. Both local fixture and remote public hosts
are allowed; URL path/query, question, page, prompt, citation, answer, and
meeting identity have no column. The store validates the same two closed
contracts before insert, and a v43 Ask row is preserved through the rebuild.
The existing local `ask-answer-generation` operation also admits the distinct
`public-web-answer-material` classification for bounded excerpts sent to the
selected loopback model; it never labels that public material as meeting data.
Reads revalidate finite time, host/provider identity, derived scope, and the
operation matrix so corrupt content-free evidence fails closed.
D389 advances `StorageSchema.version` to 45. `contextItemSearch` is a
synchronized external-content FTS5 projection over the existing context-item
`content` column, and the migration rebuilds all preexisting rows without
rewriting source records. Standard insert/update/delete triggers keep the
projection current. Product `searchNotes` joins the source row and owning
meeting, admits only live `kind = note` rows from live meetings, and orders by
FTS rank, meeting-relative offset, then note identity under an explicit limit.
It returns exact raw content and UUIDs, derives `authoredAt` from meeting start
plus the durable offset, and rejects corrupt identity, negative/non-finite
offset, or blank content. Other context kinds may exist in the shared index but
are structurally excluded at the serving query; `enhancedNote` is a separate
table with no path into the projection.
D435 advances `StorageSchema.version` to 46. `standingSkillRule` is a
device-local, content-free authority table keyed by UUID. It stores the exact
Skill ID/version, one checked trigger, one checked subject predicate, one
checked action, a daily ceiling from one through eight, checked enabled state,
and creation/update times. It has no meeting/event identity, title, attendee,
transcript, provider, destination, credential, prompt, or result column. The
trigger/predicate/action tuple is unique, reads are capped at 32, duplicate
creation returns the existing authority without mutation, and strict decoding
rejects malformed identities, unknown enums, invalid bounds, non-finite dates,
or reversed time. Rules are intentionally absent from sync aggregates and
CloudKit envelopes. This slice writes no execution state/event; deleting a rule
therefore cannot erase any future immutable execution receipt.
D436 advances `StorageSchema.version` to 47. One append-once
`standingSkillExecutionAuthority` row binds an existing standing rule and the
normal Skill execution owner to one exact event occurrence. The occurrence is
identified by a SHA-256 fingerprint over the opaque event ID plus exact start
instant; a unique action/fingerprint pair prevents duplicate observer delivery
and automatic recursion. The same transaction re-reads the exact rule,
global/per-Skill policy, one-shot dismissal, existing manual event ownership,
per-rule single flight, and the explicit local-day window before inserting the
normal confirmed execution and consuming one daily slot. The authority is not
deleted with the rule, is bounded to 32 pending reads, and never syncs or
exports.

`standingSkillArtifact` stores one immutable, format-versioned local payload
per successful standing owner. Storage admits only a non-empty payload through
128 KiB with a matching 64-character SHA-256 digest and finite creation time.
Artifact insertion and the typed `begin`/`succeed` transitions commit in one
transaction; typed automatic failure commits `begin`/`fail` together. Only an
exact `confirmed` first attempt or a recoverable `failed` owner below the
three-attempt ceiling can advance. A persisted `executing` owner is
outcome-unknown and never re-executed. Storage treats the payload as opaque;
ApplicationKit alone validates and decodes the pre-meeting brief.
D437 advances `StorageSchema.version` to 48. GRDB persists `Date` values as UTC
text with millisecond precision, so standing occurrence fingerprints now hash
the opaque event ID plus the rounded reference-date millisecond rather than a
transient floating-point bit pattern. The migration derives that identity from
the preserved calendar subject and stored start, then atomically rekeys both
the authority fingerprint and normal Skill idempotency key through unique
proposal-scoped staging values. Reads continue to reject mismatched persisted
identity; ApplicationKit compares provider events at the same durable temporal
precision while retaining exact snapshot checks for all other fields.
D455 advances `StorageSchema.version` to 49. The migration adds one partial
index over `segment(meetingID, startTime, id)` for rows whose `deletedAt` is
null. This matches the core Meeting Detail predicate and its stable transcript
order, so SQLite does not build a temporary ordering B-tree for every initial
observation and transcript refresh. The index contains no content beyond the
existing keys, excludes tombstones, changes no sync/export surface, and leaves
the correction and refined-transcript projection unchanged. Migration tests
pin both the partial predicate and the no-temporary-sort query plan.
D374 adds no schema. Its optional inclusive absolute `updatedAt` lower bound is
composed with the existing lifecycle and exact-Skill predicates before ordering
and limiting. Time-only reads retain the v35/v39 indexes; combined Skill/time
reads retain the v42 indexes. Storage owns no wall clock, rejects a non-finite
cutoff, and query-plan tests require the selected index without a temporary
sort.
D375 adds no schema or count query. ApplicationKit asks the existing indexed
receipt query for exactly one row beyond its 20- or 50-row visible window, so
StorageKit still materializes one bounded result with a maximum limit of 51.
ApplicationKit consumes that final row only as continuation evidence and never
publishes it as a receipt.
D336 adds direction-matched partial indexes for the waiting, attention, and
completed Skill execution scopes. The attention predicate intentionally keeps
unknown future states visible, and every scoped query pins its matching index
to preserve bounded newest-first reads without a temporary sort.
D337 adds a content-free central authority for offers observed by real subject
surfaces. Schema v40 stores one stable internal offer intent, unrelated review
UUID, typed reason/subject, Skill identity/version, exact normalized input-data
classes, and observed/expiry times. It also widens the dismissal key boundary
from 200 characters to 2,200 UTF-8 bytes so the existing 2,000-byte opaque
EventKit identity contract can be dismissed without altering its bytes.
D338 adds no schema. Settings dismisses by the unrelated review UUID; one write
resolves a live authority row, inserts its existing stable-intent dismissal,
and deletes the proposal. Expired, retired, or repeated UUIDs share one
content-free unavailable outcome. Reconciliation loads active dismissals in
one bounded set query and skips/deletes those rows, so a producer that read
before dismissal cannot recreate hidden authority. Execution confirmation now
receives the offer intent separately from the exact effect idempotency key,
validates exact or `offerKey:` ownership for reusable destinations, and checks
the dismissal inside the claim transaction before any new claim can proceed.
An exact owner committed before dismissal remains idempotently resolvable.
Opaque provider identity bytes are not trimmed during claim or owner resolution.
D339 adds no schema. The application adopts the existing atomic
`cancelSkillExecution` transition through a narrow proposal-UUID-only port.
Only `confirmed` may become terminal `dismissed` with one append-only `cancel`
event. Because cancellation and `beginSkillExecution` are both SQLite writes,
they have one linearized winner: cancellation first prevents handoff, while
begin first makes cancellation illegal and preserves the possibly started
effect for reconciliation rather than pretending it was stopped.
D235 adds correction transaction and replica-replay recovery gates without a
schema change.
D325 adds bounded literal meeting, canonical-person, and confirmed-commitment
catalog reads for native App Entity resolution without a schema change.
D326 adds one transactionally consistent platform-neutral Spotlight snapshot
for meeting, person, and commitment entity publication without a schema change.
D239 adopts the existing v21 review and confirmation transactions through a
narrow ApplicationKit repository; it adds no schema or presentation-owned SQL.
D243 adds an explicit append-only cross-meeting source link; it reuses schema
v20–v22 and adds no migration.
D244 adds only a storage-independent Core suggestion policy. It neither queries
nor writes StorageKit and adds no schema, index, migration, or product adapter.
D245 adds only a public fixture and adapter-neutral evaluator. It reads no
meeting database, persists no score, and does not change the D243 explicit
confirmation transaction.
D246 adds one read-only target adapter over the existing continuity schema. It
uses one snapshot and exactly three bounded set-based queries: at most 200 open
confirmed roots, at most 20 ordered source-meeting identities per root, and at
most 20 ordered evidence-segment identities per root. Ranked queries fetch one
extra related row so malformed over-bounded aggregates are omitted instead of
silently truncated. Persisted identities decode strictly. The adapter adds no
schema, index, migration, score, lifecycle interpretation, or write path.
D247 adds no StorageKit API or schema. Its CLI benchmark creates one disposable
database per case and seeds it only through existing meeting, speaker, segment,
summary, person-link, confirmation, and lifecycle transactions. Per-case
isolation prevents fixture evidence leakage, and every database is removed
after observation; the user's default store is never opened.
D248 adds one optional transient field to `SearchHit`: exact semantic search
attaches the cosine value it already computed for ranking, while lexical and
identity-only projections leave it absent. The value is not stored in SQLite,
does not alter FTS, projection, ranking, migration, sync, export, or existing
consumers, and is meaningful only with the matching embedding-profile
fingerprint held by the Application observer.

## Database

GRDB 7 (`upToNextMajor(from: 7.11.1)`), SQLite through a WAL-backed `DatabasePool` (with a bounded 5-second `busyTimeout`, zero `mmap_size`, and `DatabaseQueue` retained only for `:memory:` and isolated read-only snapshot stages), at `Portavoz/portavoz.sqlite` inside the platform Application Support container (`~/Library/Application Support` on macOS; the app container on iOS). `MeetingStore.defaultDatabaseURL` owns that default, `AppLaunchModel` opens and migrates the store off `@MainActor` before activating services, and the CLI accepts `--db`.
Concurrent readers (`portavoz-cli`, MCP stdio queries, or in-process projections) read WAL snapshots without blocking `StopRecording` or background job claims; if an external writer holds an exclusive write transaction past `busyTimeout`, explicit failure and preserved accepted-input guarantees still apply.
SQLite cannot open a WAL database read-only when its `-wal` file is missing, as after copying or restoring the `.sqlite` file alone (a normal close keeps `-wal` and `-shm` on Apple's SQLite). Copy the three files together from a closed library: whatever only the lost `-wal` held is gone, and a copy made while the library was in use can be corrupt, or pass every check and still miss recent changes. When no `-wal` exists beside the resolved file, the schema guard inspects it through an `immutable=1` URI, which creates nothing, and never returns content read that way, because `immutable` takes no locks. A newer schema is refused as `schemaNewerThanApp`, and a file that fails `PRAGMA quick_check` as `damagedWithoutWAL`, which leads the app to the recovery screen; both leave the folder untouched. If `-wal` exists after those reads, another process opened the library and may have written during them, so their result is dropped and the normal read decides. Otherwise a read-only open (CLI, MCP) fails with `MeetingStoreOpenError.needsReopen`, whose text suggests opening the app only for the app's own library, and a writable open recreates both files, then inspects, backs up and migrates as usual. An open that finds both files never pays for any of this.
A process whose `-wal` or `-shm` was deleted keeps writing to the deleted file, so recreating it would leave two processes with separate logs and lose rows. A missing `-wal` or `-shm` is therefore recreated only under SQLite's exclusive lock on the main file, taken through the VFS without reading and held until both exist: every WAL connection, readers included, keeps the shared lock on that file until it closes, so the lock proves that nobody else has the library open. Two processes starting together can block each other, so an open that cannot take it lets go completely, waits a random 5–30 ms and tries again for up to 400 ms (once, without waiting, on the main thread); if both files exist by then it opens normally. After that the open fails with `needsReopen` and creates nothing. That also applies to a read-only open that finds a `-wal` without its `-shm`, because SQLite would create a second `-shm`; when nobody else has the library open it recreates that file and proceeds. A crash halfway leaves empty files, or only `-shm`, and the next open continues from there.
Exact semantic search (`MeetingStore.searchSemantic`) keeps normalized `Float32` BLOBs as the sole SQLite authority and accelerates queries without `mmap` via a lazy in-memory `Float16` packed vector index (`SemanticVectorPackCache`, keyed by the `semantic-vector-pack` row of `derivedMaintenanceSource` that v64 triggers advance in every transaction that changes a segment's identity, meeting, vector, or tombstone, a meeting's tombstone or transcript revision, or any correction search table, so every connection and process reads the version of its own snapshot; released on capture or memory pressure) paired with an exact `Float32` dot-product rerank over the shortlisted candidates.

### Database-open recovery (D319)

The app opens the writable authority before constructing its wider service
graph. If that open fails, StorageKit exposes only two bounded primitives to
the app shell: content-free typed failure evidence and a recovery copy. The
copy resolves the source, requires an existing regular SQLite file, and copies
it plus any committed WAL with filesystem reads into a random hidden directory
under the user-selected destination. Only that private snapshot is opened with
GRDB `readonly` (as `immutable` when the source had no `-wal`); SQLite online backup writes `portavoz.sqlite` beside it. It
closes both queues, requires `PRAGMA quick_check` to return exactly `ok`, sets
the stage/database to mode `0700`/`0600`, removes the private input snapshot,
and renames the stage to a unique visible folder. An existing name is never replaced; corrupt input, unavailable
source/destination, integrity failure, or publication race removes only the
hidden stage. A main-file or WAL size/modification change across the private
copy also fails closed rather than publishing a mixed point in time. The source is never opened through `MeetingStore`, so no
migration/configuration write can occur, and it is never renamed or deleted.

### Pre-migration backups (D738)

Before pending migrations run on a `.readWrite(backupBeforeMigration: true)`
open, `MeetingStore` writes a quick-checked online copy to
`pre-migration/portavoz-vNNNN-<UTC time>-<8 hex>.sqlite` beside the database
(folder `0700`, file `0600`). After the migrations succeed it removes copies older
than 14 days, even the last one, and then the oldest beyond
`maxPreMigrationBackups` (5). A failed migration, or an open without pending
migrations, removes nothing. The app then calls
`deleteExpiredPreMigrationBackups()` for the age rule: in the background after
launch, when it becomes active, and when Settings lists the copies. After a
failure it does not repeat it until the next launch or a user deletion. The copy
that the open store created is exempt from both. Age comes from the
UTC stamp in the name. A copy stamped in the future uses its modification date
instead, which is reset to now so that it still expires.

No automatic removal, by age, by the limit or after a purge, touches a copy that
may be the only good version. `mayHoldMeetings(besides:)` opens each finished copy
read-only and `immutable`, and keeps it when it cannot be read or has a meeting
that is in neither `meeting` nor `meetingSyncState`, whose rows outlive a purge. A
new library that replaced a missing file therefore removes no older copy. Then
`quick_check` must pass on the live database. After a migration, the check that
validated the new copy counts instead. The check runs only when a file is about to be
deleted and reads the whole database: 0.85 s for 345 MB and 3.3 s for 1.4 GB on
an Apple silicon Mac. The confirmed deletion in Settings
skips both conditions. `checkLibraryHealth()` runs the same check for its
confirmation: `sound`, `damaged`, or `unchecked` when it could not finish. A busy
database or a failed read is never `damaged` (`provesDamage`), and makes an
automatic removal `failed`.

A copy is one `.sqlite` file plus any `-wal`/`-shm`/`-journal` sidecar. A hidden
`.partial` stage, or sidecars without their file, count as an interrupted copy:
they are listed and deleted like any other, and expire after 24 hours because
another process may still be writing them. Links, folders and any other file name
are ignored.

`preMigrationBackups()` lists the copies and throws when the folder cannot be read;
a copy that cannot be inspected is listed without a size, and
`mayHoldOtherMeetings` marks those that only the user deletes. Expiry does not
report an unreadable folder as a failure. `deletePreMigrationBackups()` removes
what it can and returns whether listing the folder again finds none. Expiry and
`deletePreMigrationBackups(afterPurging:)` return a `PreMigrationBackupRemoval`:
`finished`, `failed`, `keptDamagedLibrary`, or, for a purge, `keptOtherMeetings`
when a kept copy may hold the purged meeting. Text erased by other means than a
meeting purge, such as cleared search history, stays in the copies until they
expire.

### Schema (`v1`–`v74` migrations registered in `Sources/StorageKit/Schema.swift`)

Singular camelCase tables, 1:1 with Codable records:

| Table | Key columns |
|---|---|
| `meeting` | id (UUID TEXT PK), title, startedAt, endedAt, language, audioDirectory (RELATIVE), retention, visibility (reserved), **lifecycleState**, **transcriptRevision**, **lastProcessingError** (v6), createdAt/updatedAt/deletedAt, **calendarEventID** (v65: nullable, 1–2 000 bytes, the calendar event a recording was started from; local to this Mac, outside `Meeting` and `MeetingRecord`, so it is never synced, exported or cleared by a full-row write; partial index `meeting_on_calendarEventID` on identifier, startedAt descending and id over live linked rows, D683) |
| `dictationMeetingNote` (v57) | local link (dictationID → dictationRecord, meetingID → meeting, unique contextItemID → contextItem, all ON DELETE CASCADE; primary key dictation + meeting) recording which meeting note was copied from which dictation; see Legacy dictation data |
| `dictationRecordSearch` (v55) | FTS5 external content over `dictationRecord.text` and `originalText`, `unicode61` tokenizer, kept in sync by GRDB triggers; see Legacy dictation data |
| `dictationHistoryPolicy` / `dictationRecord` (v54, v56) | one consent row (isEnabled, keepsOriginal, retentionDays 7/30/90, generation, and since v56 exposesToAgents) and saved dictations keyed by session UUID with `(createdAt, id)` index; see Legacy dictation data |
| `meeting_on_audioDirectory` (v53) | nonunique `(audioDirectory)` index for exact compression-directory ownership; duplicate rows remain valid evidence, and admission reads at most two matching owners before refusing ambiguity |
| `speaker` | id, meetingID (FK CASCADE), label (S1/Me…), displayName, isMe, personID? (v8, FK SET NULL), tombstone |
| `segment` | id, meetingID, speakerID?, channel, text, language?, startTime/endTime, confidence?, isFinal, **embedding BLOB** (v2), **embeddingFingerprint** (v17), generationRunID? (v6), tombstone |
| `summary` | id, meetingID, recipeID, language, markdown, **version** (UNIQUE meetingID+recipeID+version — immutable snapshots), **fingerprint** (v4, D25 — language-independent material identity; NULL in old snapshots = never match), generationRunID? (v6) |
| `actionItem` | id, summaryID (FK CASCADE), meetingID, text, ownerSpeakerID?, isDone (the MUTABLE exception), tombstone |
| `contextItem` (v3) | id, meetingID (FK CASCADE), kind (note/link/codeSnippet/file), content, timestamp (seconds from start), tombstone — user notes (D28) |
| `mcpLiveWindowPolicy` / `liveRecordingCaption` (v70) | singleton local-only opt-in policy (`id = 1`, `allowLiveRecordingRead` defaulting OFF) and bounded ephemeral live caption mirror (FK CASCADE on `meeting`, cleared on opt-out and recording stop) |
| `searchQueryHistoryPolicy` / `searchQueryHistory` (v72) | singleton device-local policy (`id = 1`, `isEnabled DEFAULT 1`, monotonic `generation`) and scope-partitioned recent query table (`scope`, `query`, `normalizedQuery`, `lastSearchedAt`, monotonic `sequence`) with `UNIQUE(scope, normalizedQuery)` and `searchQueryHistory_on_scope_recency` index; excluded from sync, exports, Spotlight, and diagnostics |
| `segment.rawText` (v73) | nullable pre-normalization text column preserving verbatim transcription output whenever deterministic or phonetic vocabulary normalization rewrites `segment.text`; device-local, never synced or bundled |
| `segmentWords` (v74) | local-only table (`segmentID TEXT PK REFERENCES segment(id) ON DELETE CASCADE`, `data BLOB NOT NULL`) storing compact text-free binary word timings (21-byte header with `version`, `segmentStartMs`, `segmentEndMs`, `wordCount` + 11 bytes/word `utf8Length`, `startDeltaMs`, `endDeltaMs`, `flags`) for eligible `.system`/`.room` aligned segments; excluded from sync, bundles, `detail(_:)`, and UI observations; hydrated by `postCaptureDetail(_:)` (read by every post-capture job, consumed only by diarization) and opt-in `meetingLibrarySnapshot(_:includeSegmentWords: true)` (untranslated non-Gist `.srt`/`.vtt` export only), pruned when cast replacements, audio trim, or direct saves retire or change their segment, and preserved across sync replay only when `text`, `startTime`, `endTime`, `channel`, and `rawText == nil` match (D728) |
| `contextItemSearch` (v45) | FTS5 external-content projection over `contextItem.content`, synchronized by insert/update/delete triggers; product note search joins the live source and owner, structurally admits only raw `kind = note` rows, and never indexes `enhancedNote` (D389) |
| `companionCard` (v5) | id, meetingID (FK CASCADE), question, answer, kind, source, directed, askedAt, generationRunID? (v6), createdAt/updatedAt/deletedAt — reviewable Apuntador snapshot (D26) |
| `audioAsset` (v6) | id, meetingID, channel, role, unique relativePath, optional finalized media metadata/checksum/levels, healthStatus, sourceAssetID lineage, createdAt/updatedAt/supersededAt/deletedAt |
| `processingJob` (v6) | durable job state, priority/progress, retries, scheduling/lease/error timestamps; UNIQUE meetingID+kind+inputFingerprint; equal-timestamp reads use SQLite insertion order rather than random UUID order |
| `generationRun` (v6) | provider/model/config/input/output/outcome/metrics envelope; nullable `generationRunID` FKs exist on segment, summary, and companionCard. Manual/post-refine and durable post-capture (external-audio imports included) successful summaries link atomically; accepted Refine links every replacement segment; generated live/post-Refine/explicit-review Apuntador cards link one current-workflow run and record only conservative external destination scope when transfer is attempted; failed/cancelled attempts persist separately (D62–D67/D331) |
| `outboxEvent` (v6) | idempotent external-side-effect envelope with delivery state, attempts, and retry/delivery timestamps; `claimPostMeetingAction` writes one `post-meeting-action` row per meeting, and a completed import writes an `import-completed` row under the same key with the preferences stored for it, which survives a merge, is never synced or exported, and is erased by purge; a merge copies the source's claim when it really ran (`attempts` > 0), so the Shortcut runs once |
| `meetingPreference` (v6) | one row per meeting for independent transcript/summary language modes and optional recipe/summary/refine engines |
| `dataEgressEvent` (v7) | immutable content-free attempt: meeting, operation, conservative destination scope/host, classification, consent, provider/model, and attemptedAt; indexed by meeting/time |
| `globalDataEgressEvent` (v43/v44) | immutable content-free attempt for local whole-library Ask generation or one consented direct-Web source request; checked operation/classification/consent/provider/model/scope matrix, with no meeting, URL path/query, question, page, prompt, citation, or answer column (D385/D387) |
| `privacyReceiptCoverage` (v7) | singleton `meeting-content-egress` row with the migration timestamp that bounds trustworthy receipt history |
| `person` (v8) | id, preferredName, createdAt/updatedAt/deletedAt — one user-confirmed human identity independent from meeting observations |
| `personAlias` (v8) | id, personID (FK CASCADE), normalizedAlias, source, confidence, createdAt/updatedAt/deletedAt; unique per person+alias but deliberately repeatable across people |
| `summaryClaim` (v9) | id, summaryID (FK CASCADE), kind (`overview` only), sourceTranscriptRevision, createdAt; unique summary+kind |
| `summaryClaimSegment` (v9) | id, claimID (FK CASCADE), segmentID? (FK SET NULL), ordinal, createdAt; unique claim+ordinal and claim+live-segment |
| `summaryClaimFeedback` (v10) | claimID (PK/FK CASCADE), kind (`correction` or `unsupported`), correctionText?, createdAt/updatedAt/deletedAt; one current mutable assessment per immutable claim |
| `summaryDecisionEvidence` (v11) | id, summaryID (FK CASCADE), sectionOrdinal, bulletOrdinal, sourceTranscriptRevision, createdAt; unique summary+section+bullet |
| `summaryDecisionEvidenceSegment` (v11) | id, decisionID (FK CASCADE), segmentID? (FK SET NULL), ordinal, createdAt; unique decision+ordinal and decision+live-segment |
| `summaryActionItemEvidence` (v12) | id, actionItemID (unique FK CASCADE), sourceTranscriptRevision, createdAt; one immutable evidence aggregate per durable task |
| `summaryActionItemEvidenceSegment` (v12) | id, evidenceID (FK CASCADE), segmentID? (FK SET NULL), ordinal, createdAt; unique evidence+ordinal and evidence+live-segment |
| `companionCardEvidence` (v13) | id, cardID (unique FK CASCADE), sourceTranscriptRevision, createdAt; one immutable evidence aggregate per Apuntador card |
| `companionCardEvidenceSegment` (v13) | id, evidenceID (FK CASCADE), role (`question` or `answer`), segmentID? (FK SET NULL), ordinal, createdAt; unique evidence+role+ordinal and evidence+role+live-segment |
| `meetingSyncState` (v14) | meetingID (TEXT PK, deliberately no FK), localGeneration, acknowledgedGeneration, changedAt, isDeleted; content-free coalesced mutation state with pending index and purge-surviving deletion evidence |
| `segmentSearch` | FTS5 external-content over segment.text, synchronized by ai/ad/au triggers |
| `segmentCorrectedText` (v33/v37) | segmentID (TEXT PK, FK cascade), meetingID (FK cascade, indexed), correctionID (UNIQUE, FK cascade), baseTranscriptRevision, non-empty text, optional language, updatedAt, optional embedding BLOB and embeddingFingerprint; disposable one-row-per-segment projection of the active `replaceText` correction (D313), rebuilt transactionally with every correction/revision write and backfilled at migration; v37's derived vector belongs only to the exact current corrected source (D330) |
| `segmentCorrectedSearch` (v33) | FTS5 external-content over segmentCorrectedText.text, synchronized by GRDB triggers exactly like `segmentSearch` |
| `transcriptCorrectionSearchState` (v36) | meetingID (TEXT PK, FK cascade), baseTranscriptRevision, 64-character effective correctionRevision; sparse content-free lineage for active overlays only, rebuilt in the same transaction as corrected text and used to fence Spotlight summaries/text (D329) |
| `meetingVoiceColumns` (v61) | meetingID (TEXT PK, FK cascade), duration (seconds, ≥ 0), columns BLOB (one byte per column, ≤ 2 000), updatedAt; disposable voice strip cache, see Voice strip columns (D648); v66 adds `channel`, `text` and `confidence` to the segment trigger, as for the brief lines, and empties both caches once (D688) |
| `meetingVoiceColumnsVoice` (v61) | meetingID FK cascade to `meetingVoiceColumns`, voiceIndex (0–254), speakerID, talkSeconds, firstHeard; primary key meeting + index; the strip's voice index map in first-heard order |
| `meetingBriefSource` (v62) | id (INTEGER autoincrement PK), eventID (1–2 000 bytes), eventStartAt (indexed), unique eventID + eventStartAt, sourceMeetingID (FK cascade, indexed), preparedAt, linesBuiltAt (NULL = lines need a rebuild); the previous occurrence chosen for one occurrence of an upcoming event, see Brief lines (D650) |
| `meetingBriefLine` (v62) | sourceID FK cascade to `meetingBriefSource`, ordinal (≥ 0), speakerID, kind (`quote`, `commitment`, `question`), text (nonblank), segmentID (nullable), time (seconds, ≥ 0), status (`said`, `unresolved`, `open`, `closed`, checked against kind), dueAt (only when `open`); primary key source + ordinal; disposable cache |
| `meetingPlaybackPosition` (v63) | meetingID (TEXT PK, FK cascade), positionSeconds (≥ 0), heardAt (nullable: first time playback reached the end), updatedAt; where listening stopped, see Playback position (D653) |
| `speakerNameProposal` (v68) | meetingID FK cascade, speakerID FK cascade (indexed), primary key meeting + speaker; speakerLabel, name, source (`voice`, `calendar`, `transcript`), evidence (nullable), state (`applied`, `suggested`), createdAt; CHECK that `applied` comes only from `voice` or `calendar`. Names found after capture, see Speaker name proposals (D694) |
| `speakerNamingPending` (v68) | meetingID primary key FK cascade; transcriptRevision (>= 0), deferrals (>= 0, passes the resource governor held back), createdAt. Written in the transaction that publishes a diarization and deleted when its naming pass finishes, so a pass lost to a quit is resumed and a meeting without one is never named automatically |
| `summaryNameReadmission` (v68) | meetingID primary key FK cascade; readmissions (>= 0), updatedAt. How many summaries a meeting got back because its speakers' names or voices changed, capped by `MeetingStore.maxSummaryNameReadmissions` and deleted by each transcript correction |
| `speakerNameDeclined` (v68) | meetingID FK cascade, nameKey (folded name), primary key meeting + nameKey; name, source, declinedAt. Names undone or dismissed in a meeting, whichever speaker carried them |
| `exportedIssueLink` (v69) | id primary key, meetingID FK cascade (indexed), actionItemID (indexed), commitmentID FK setNull (indexed), provider (`github`, `linear`), externalRef, issueURL (`https://...`), remoteState (`open`, `closed`, `completed`, `canceled`, `unknown`), remoteStateCheckedAt (nullable), exportedAt, updatedAt; UNIQUE `(actionItemID, provider, issueURL)` with upsert preserving cached remote state. `v69` also expands `dataEgressEvent` CHECK constraints for `check-github-issue-status` / `check-linear-issue-status` receipts |
| `transcriptStructuralSearchRow` (v38) | resultID (TEXT PK), indexed meetingID/correctionID FK cascade, baseTranscriptRevision, checked split/merge kind, non-empty text, optional language, start/end time, updatedAt, optional embedding BLOB and embeddingFingerprint; disposable current structural retrieval units keyed by split-part UUID or merge-correction UUID (D334) |
| `transcriptStructuralSearchSource` (v38) | resultID (FK cascade), ordered accepted segmentID (indexed FK cascade), composite PK and unique result+source; exact immutable provenance for each structural retrieval unit |
| `transcriptStructuralSearch` (v38) | FTS5 external-content over transcriptStructuralSearchRow.text, synchronized by GRDB triggers |
| `skillExecutionEvent` (v31) | append-only predecessor-linked confirmation/begin/succeed/fail/cancel history with attempt, typed failure category, and unclamped occurrence time; no message or meeting-derived content (D293/D335); receipt inspection reads this chain and its state projection in one SQLite snapshot, verifies every predecessor and the projected latest-event tail, preserves row insertion as causal order, probes at most 257 rows to enforce a 256-event materialization ceiling, and rejects unknown persisted categories instead of erasing them |
| `skillExecutionState` (v31/v41) | one idempotency-keyed current projection per proposal with the latest event, attempt, monotonic updatedAt, and current typed failure category (added/backfilled in v41); triggers require the category exactly when state is `failed`. Unknown future states fail closed as possibly executed rather than retryable and remain visible in the v39 attention scope (D293/D336/D341). D338 changes no identity: the claim resolves an exact existing owner first, then validates its separate offer identity and durable dismissal before writing a new projection |
| `skillExecutionSubject` (v41) | exact content-free subject captured atomically for each newly confirmed execution: one checked meeting, commitment, or bounded opaque calendar identity keyed by proposal UUID. Meeting/commitment FKs cascade only this recovery authority while the receipt survives; legacy rows are deliberately not backfilled or inferred from idempotency/offer keys (D341) |
| `skillOfferDismissal` (v34/v40) | offerKey (TEXT PK, stable skill+subject intent identity), skillID, dismissedAt; durable terminal "the user said no" for one skill offer (D316) — deliberately keyed by intent, never by the per-render proposal ID; v40 rebuilds the bound to 2,200 UTF-8 bytes without trimming opaque provider identities (D337). D338 lets Storage resolve and write this tombstone from an unrelated review UUID without returning the stable key |
| `skillOfferProposal` (v40) | content-free active-offer authority keyed internally by stable intent, with unique random review UUID, Skill identity/version, typed reason and exactly one meeting/commitment/calendar subject, proposed/last-observed times, and optional expiry; meeting and commitment FKs cascade while opaque calendar identities expire at event start (D337). D340 may resolve one current subject transiently after an explicit opaque-UUID action, but the bounded list projection remains subject-free |
| `skillOfferProposalInput` (v40) | normalized exact input-data classes for one active offer, composite offer+class primary key, and cascade cleanup; contains categories only, never title, transcript, preview, argument, destination, or recipient content (D337) |
| `skillOfferProposal_on_review` (v40) | `(lastObservedAt DESC, offerKey ASC)` index pinned by the bounded central Proposed review; expired calendar rows are pruned before the walk and input classes are loaded in one bounded batch (D337) |
| `skillControl` (v35) | singleton id=1, checked Boolean global pause, monotonic updatedAt; content-free device-local override shared by proposal and execution admission (D317) |
| `skillDisablement` (v35) | checked non-empty skillID primary key plus disabledAt; sparse per-skill deny set, so a missing row means individually enabled and pausing never destroys that choice (D317) |
| `standingSkillRule` (v46) | device-local content-free UUID authority with exact Skill ID/version, closed trigger/predicate/action tuple, daily ceiling 1...8, enabled state, and timestamps; unique action tuple, bounded to 32 rows, strict fail-closed decoding, no sync/export payload, and no execution history ownership (D435) |
| `standingSkillExecutionAuthority` (v47/v48) | append-once exact-occurrence authority keyed by the normal Skill proposal owner, with rule snapshot identity (deliberately no rule FK), closed action, unique action/SHA-256 occurrence fingerprint over opaque event identity plus the persisted millisecond start, explicit bounded local-day window, and authorization time; preserves historical duplicate and daily-budget evidence after rule deletion, with no title, attendee, transcript, prompt, result, sync, or export payload (D436/D437) |
| `standingSkillArtifact` (v47) | one immutable local format-versioned artifact per standing proposal, capped at 128 KiB and protected by a persisted SHA-256 digest; insertion and successful Skill settlement are atomic, while ApplicationKit owns decoding (D436) |
| `skillExecutionState_on_recent` (v35) | `(updatedAt DESC, proposalID ASC)` index for the bounded newest-first Skills receipt projection; avoids a temporary full-history sort as execution history grows and serves D374 time-only ranges without a schema change (D317/D374) |
| `skillExecutionState_on_waiting` (v39) | partial `(updatedAt DESC, proposalID ASC)` index where state is `confirmed`; serves only user-approved executions that have not begun (D336) |
| `skillExecutionState_on_attention` (v39) | partial `(updatedAt DESC, proposalID ASC)` index where state is neither waiting nor terminal; the negative predicate admits unknown future states fail closed (D336) |
| `skillExecutionState_on_completed` (v39) | partial `(updatedAt DESC, proposalID ASC)` index for `succeeded` and pre-handoff `cancelled` terminal executions (D336) |
| `skillExecutionState_on_recent_skill` (v42) | complete `(skillID, updatedAt DESC, proposalID ASC)` index for exact-Skill newest-first review and combined exact-Skill/update-time ranges (D373/D374) |
| `skillExecutionState_on_waiting_skill` / `_attention_skill` / `_completed_skill` (v42) | partial `(skillID, updatedAt DESC, proposalID ASC)` indexes with the exact v39 lifecycle predicates; filtered and combined Skill/time queries pin the matching index and retain the same bounded order without a temporary sort (D373/D374). Each receipt gains one complete plus one state-scoped filtered entry in addition to its v35/v39 entries, an explicit write/disk tradeoff guarded by migration and query-plan tests rather than an inferred latency claim |
| `enhancedNote` (v15) | id, meetingID (UNIQUE, FK cascade), markdown, language, inputFingerprint (all checked non-empty), generationRunID (FK `setNull`, device-local), createdAt/updatedAt/deletedAt; ONE regenerable enhanced-notes document per meeting (D135), replaced in place preserving createdAt, portable via v15-registered `enhancedNote_sync_ai/au/ad` triggers over [markdown, language, inputFingerprint, deletedAt] |
| `derivedMaintenanceSource` (v18) | kind (TEXT PK), sourceGeneration, updatedAt; content-free mutation identity for derived work, never a progress cursor; v64 adds the `semantic-vector-pack` kind, which only keys the in-memory semantic pack |
| `derivedMaintenanceJob` (v18) | content-free kind/profile/source operation identity, bounded attempts and scheduling time, lease owner/expiry, stable error code and timestamps; independent from meeting lifecycle |
| `transcriptCorrection` (v19) | immutable event identity, meeting FK, accepted revision, typed kind, user author, source device, optional unique superseded event, timestamps, and optional tombstone; only one monotonic tombstone transition may update a row |
| `transcriptCorrectionTarget` (v19) | correction FK plus ordered accepted segment identity; unique per correction, deliberately no segment FK so source replacement cannot erase history |
| `transcriptCorrectionPayload` (v19) | one typed scalar payload for replace/speaker/merge operations; text, language, and speaker fields are decoded against the parent kind |
| `transcriptCorrectionPart` (v19) | stable split-row identity plus correction FK, ordinal, text, optional speaker/language, and finite ordered interval |
| `commitment` (v20) | confirmed continuity identity, optional exact canonical person FK, immutable title/createdAt, current `confirmed`/`done`/`dismissed` projection, optional due date, timestamps, and tombstone |
| `commitmentSource` (v20) | commitment FK plus typed generated-action-item, user-note, or manual source; durable meeting/action/note identities and optional transcript revision intentionally have no ownership FK |
| `commitmentEvidenceSegment` (v20) | source FK, ordered typed evidence role, and optional durable segment identity without a segment FK so later source retirement cannot rewrite history |
| `commitmentEvent` (v20, v28) | immutable append-only confirm/reassign/reschedule/complete/reopen/dismiss event with optional exact person FK, historical source-meeting identity, and optional non-confirm source transcript revision |
| `commitmentEventEvidenceSegment` (v28) | event FK plus immutable ordered exact segment identity; deliberately no segment FK so source purge preserves history while serving becomes unavailable |
| `commitmentReviewDecision` (v21) | action-item PK/FK plus current `dismissed` or future-dated `deferred` treatment, timestamps, and tombstone; no candidate text, owner, deadline, or evidence payload |
| `commitmentReminderEvent` (v23) | immutable predecessor-linked schedule/present/snooze/dismiss/cancel delivery fact with exact commitment and due-date fence |
| `commitmentReminderState` (v23) | one bounded current scheduled/presented/dismissed/cancelled projection whose latest event belongs to the same commitment |
| `commitmentFieldPresentation` (v24) | immutable first presentation per generated action item; opaque presentation/source identities, coarse language, optional SHA-256 owner token and suggested due date, and presentation time; deliberately no meeting FK or content |
| `topic` (v25) | UUID identity, lifecycle timestamps, optional active-topic redirect, and tombstone; labels never define identity |
| `topicAlias` (v25) | immutable topic-owned normalized presentation alias plus proposal origin; unique only within one topic and deliberately repeatable across topics |
| `topicMeetingEvidence` (v25) | immutable topic/meeting/segment/revision evidence plus exact observed alias, proposal origin, user resolution, and optional profile-local similarity candidate metadata; source identities deliberately have no meeting or segment FK |
| `topicIdentityEvent` (v25) | immutable append-only merge/split event with source and target topic UUIDs |
| `decisionContinuity` (v26) | stable explicitly confirmed decision UUID, immutable statement/creation, current confirmed/superseded/reversed projection, timestamps, and tombstone; observed generation never enters this table |
| `decisionContinuitySource` (v26) | immutable accepted source with decision, generated-decision, summary, meeting, source revision, exact observed wording, and observed/linked times; source identities deliberately have no ownership FK |
| `decisionContinuityEvidenceSegment` (v26) | source FK plus exact ordered durable segment identity without a segment FK, preserving provenance after source purge |
| `decisionContinuityEvent` (v26) | immutable confirm or one terminal supersede/reverse event; confirmation names its owned source and a terminal event names the newer confirmed successor |
| `meetingMemoryGraphProjectionState` (v27) | singleton active profile fingerprint, completely published source generation, and update time; readers require exact current readiness |
| `meetingMemoryGraphInvalidation` (v27) | one coalesced replay cursor per meeting/person/topic/decision/commitment scope; newer authoritative mutations replace generation instead of appending derived history |
| `meetingMemoryGraphMeetingPerson` / `meetingMemoryGraphMeetingTopic` / `meetingMemoryGraphMeetingDecision` / `meetingMemoryGraphMeetingCommitment` / `meetingMemoryGraphCommitmentPerson` (v27) | disposable typed adjacency with symmetric traversal indexes; every edge is rebuilt from authoritative source tables and owns no provenance |
| `meetingQuestion` (v29) | stable topic-scoped UUID, immutable reviewed wording and opening meeting/revision/primary segment, current open/resolved/dismissed projection, latest event identity, timestamps, and tombstone |
| `meetingQuestionEvidenceSegment` (v29) | question FK plus immutable ordered opening segment identity; exact identity has no segment FK so purge does not rewrite history |
| `meetingQuestionEvent` (v29) | immutable resolve/reopen/dismiss event with question FK, exact source meeting/revision/primary segment, and strictly increasing occurrence time |
| `meetingQuestionEventEvidenceSegment` (v29) | event FK plus immutable ordered exact segment identity without a segment FK |
| `meetingMemoryGraphMeetingQuestion` / `meetingMemoryGraphTopicQuestion` (v29) | disposable question topology from live explicit authority; status remains outside the graph |
| `decisionTopicLink` / `decisionTopicLinkSource` / `decisionTopicLinkEvent` (v32) | explicitly confirmed "decision is about topic" authority (D308): `confirmed`/`retracted` projection with a partial-unique active pair, immutable sources copying the exact summary/meeting origin and observed statement (no foreign keys — purge cannot erase why the user linked), append-only one-confirm/one-retract events. Focused schema-trigger builders independently enforce projection immutability, append-only history, valid retraction, and confirmation from evidence the decision itself already owns as a `decisionContinuitySource`, so meeting co-occurrence can never found a link from any code path. The confirmation writer preserves validation order, constructs typed link/source/event material only after authority succeeds, and inserts all three inside one GRDB write transaction; reused child identities therefore leave no partial authority |
| `meetingMemoryGraphDecisionTopic` (v32) | disposable aboutness edge derived from confirmed live links alone, targeting the topic family's current root; rebuilt under both decision and topic scopes and mutation-tested against co-occurrence in each |

The whole projection is scale-gated (D312): at 10k meetings every longitudinal job answers between 2.3 and 76.1 ms p95 against the 250 ms interactive budget, recursive-CTE family/chain traversal stays under 6 ms, and the graph-engine decision gate stays closed. Full rebuild-from-zero originally measured superlinear (17.6 min at 10k, driver: per-scope `liveTopicRecords`); D314 moved rebuild-scope family resolution into recursive CTEs (`topicFamilyRootID` / `topicFamilyMemberIDs`, same throw-on-cycle and throw-on-unavailable-redirect semantics as the in-memory walk, scoped to the family actually touched) and a full 10k rebuild now takes 27.2 s at 1 892.9 edges/s — near-linear against 1k. Query-lane call sites deliberately keep their measured shape. Evidence: `docs/evidence/meeting-memory-graph-scale-20260807.json` and `docs/evidence/meeting-memory-graph-rebuild-20260807.json`; harness: `MeetingMemoryGraphScaleTests` (structural invariants and per-query statement counts always on; D632 gives elapsed time to `make graph-scale-benchmark`).

`MeetingStore+DecisionRelationshipQuery` (D309) serves `decisionConflicts` and `changeSince` from that authority: candidates come only from `decisionTopicLink`, the projection edge is cross-checked (a missing edge abstains as inconsistency), and each fact rehydrates both decisions' statements and current evidence — replaced first, successor second — through decision continuity. `changeSince` resolves its exact anchor meeting before any topology and abstains `missingTemporalBaseline` on an unknown baseline; a topic whose decisions carry no confirmed relationship abstains `unsupportedConflict`. Exact anchor and fact filters run before pagination; the complete filtered count determines `hasMore`, but endpoint evidence is hydrated only until the visible page is full, so later matches add neither unbounded reads nor out-of-page omission counts.

`MeetingStore+DecisionHistoryQuery` (D310) serves only current confirmed
decisions linked to the exact topic family. It excludes superseded/reversed and
filtered decisions before visible pagination, cross-checks every authority link
against the disposable projection, and rehydrates exact current evidence only
while the requested page still has capacity. Later matches still determine
`hasMore`; they do not add evidence reads or omission counts outside that page.
An empty hydrated page preserves typed stale, unavailable, or insufficient-
confirmation abstention instead of weakening the evidence contract.

## Bounded confirmed-topic catalog (D362)

`MeetingStore.confirmedTopics(matching:limit:)` is a read-only selector input,
not a factual graph query. It accepts only 1...50 rows. An empty search returns
live unmerged topics in stable label/creation/identity order. A normalized text
search matches active `topicAlias` rows, escapes every SQL `LIKE` metacharacter,
and uses a recursive SQLite CTE to follow each matched merged child to its
current live root. Roots are de-duplicated and limited before Swift hydration;
deleted topics, deleted aliases, unavailable chains, and cycles produce no
candidate rather than an inferred identity.

StorageKit and ApplicationKit independently limit query text to 120 characters;
ApplicationKit exposes the read behind `ConfirmedTopicCatalogReading`. The
returned label is presentation metadata only: full Ask must submit the selected
exact `TopicID` to the existing `LoadDecisionHistory` boundary. This adds no
schema, migration, write path, FTS table, graph engine, sync/export field, or
model dependency.

Schema v16 adds the partial
`meeting_on_live_startedAt_id(startedAt DESC, id ASC)` index for deterministic
newest-first keyset scans. It contains no new data and is copied into a backup
stage with the database.

Schema v17 adds nullable `segment.embeddingFingerprint`. Existing vectors have
no trustworthy model/pipeline identity, so the migration clears only their
derived embedding BLOB and fingerprint to the established `NULL` replay cursor.
It does not rewrite transcript text, segment identity, meeting revisions, or
FTS rows. Background maintenance may therefore rebuild a compatible vector
space while exact search remains available.

Schema v18 adds `derivedMaintenanceSource` and `derivedMaintenanceJob` for
independent semantic-maintenance ownership. Five triggers advance the semantic
source generation for segment insertion, source-relevant segment update,
segment deletion, meeting transcript/tombstone update, and meeting deletion.
Embedding and fingerprint publication do not advance it. Existing live
libraries seed generation one; empty libraries seed zero. The migration does
not rewrite transcript, FTS, vector, profile, meeting lifecycle, or user data.

Schema v19 adds empty normalized transcript-correction tables and immutable
payload/update triggers. It rewrites no meeting, segment, speaker, accepted
revision, FTS row, vector, or generated artifact. Every schema v1-v18 database
migrates through the same additive step, and legacy/imported meetings remain
valid with no synthetic events. Parent deletion cascades the correction history;
target identities intentionally outlive source-row retirement because they have
no segment foreign key.

Schema v20 adds empty confirmed-continuity tables, indexes for status/due date,
person/status, source lookup, and event history, plus immutability triggers for
the commitment identity and all source/evidence/event rows. The migration does
not inspect action items, infer owners, create candidates, or synthesize
commitments. Confirmation inserts the current projection, one explicit source,
and the first `confirm` event atomically. Generated action items qualify only
when their immutable evidence is nonempty, current-revision, live, and
meeting-local; user notes and manual entries remain explicitly user-authored
origins. Ownership accepts the explicit local user, an exact live `PersonID`,
or an unassigned state. Later transitions append one validated event and update
the current projection in the same transaction; invalid lifecycle edges write
nothing.

D256 exposes complete, reopen, and due-date reschedule from the global Radar
without changing the then-current schema v22. `ManageCommitmentRadar` supplies a fresh event
identity and timestamp to the same `applyCommitmentTransition` transaction, so
the event append and current-projection update remain atomic. A Radar action has
no new source meeting because the user is changing existing confirmed truth,
not asserting that another meeting supplied the change. Reminder snooze is not
encoded as reschedule and awaits its own delivery-history contract.

Schema v23 adds that empty, local-only delivery contract without synthesizing
any reminder. `commitmentReminderState` keeps one bounded current projection
per confirmed commitment, while immutable `commitmentReminderEvent` rows retain
schedule, present, snooze, dismiss, and cancel history. Every transition appends
the event and updates the projection in one transaction. Schedule and active
delivery transitions are accepted only while the commitment is open and its
current due date exactly matches the captured source fence; a changed or
completed commitment cannot present stale work. Snooze preserves that source
deadline but changes only `scheduledFor`, so it never appends a continuity
reschedule event or mutates `Commitment.dueAt`. Composite latest-event identity,
single-predecessor chaining, immutable-history, and monotonic-time constraints
protect direct SQLite upgrades and relaunch.

D258 reads one bounded reconciliation page: every live confirmed commitment
with a due date and no reminder state, plus every active reminder that may need
cancellation. Terminal states stay outside the operational page so they cannot
consume its capacity. A window count makes truncation observable, and the
application workflow refuses a partial page. Matching schedules require no
history write. A changed due date
uses one transaction to append cancel then schedule and save only the final
projection, avoiding a terminal-state gap. D259 can additionally reconstruct a
valid schedule/present pair when the content-free platform request was already
delivered but an earlier persistence attempt was interrupted. Terminal
cancellation accepts a
soft-deleted commitment row so stale platform delivery can be retired; initial
schedule, present, and snooze still require a live confirmed commitment and its
exact due-date fence. The concrete notification adapter, permission recovery, UI,
sync/export, bundles, CLI, and MCP remain outside StorageKit.

Schema v24 adds one immutable `commitmentFieldPresentation` row for the first
real presentation of a generated action item. The source identity remains even
if regeneration retires or deletes the action item because the table
deliberately has no foreign key. It stores no meeting identity, text, name,
path, or provider material. Capture validates the source against the ended
meeting's newest live summary and complete current direct evidence before the
first insert; a repeated call returns the original row rather than moving the
cohort. Only an exact live canonical-person suggestion receives a
domain-separated SHA-256 owner token, and no due date is stored because the
current generated-work flow infers none.

The current 90-day field-quality adapter executes one bounded SELECT over the
immutable presentation, current review state, source activity, and the first
confirmation event. It reads at most 50,001 rows and fails closed above Core's
50,000-observation limit. Confirmation values come from the immutable first
confirm event rather than the mutable commitment projection; a retired source
without terminal review becomes `withdrawn`. This evidence is local-only and
does not enter CloudKit, portable bundles, diagnostics, CLI, MCP, or exports.

Schema v25 adds relational topic continuity while keeping SQLite authoritative.
`topic` provides UUID identity and a current redirect projection. Labels live
only in immutable `topicAlias` candidates; equal normalized aliases may point
to different topics. `topicMeetingEvidence` retains exact meeting, segment, and
transcript-revision provenance even after the source is physically removed.
Availability is derived when read: the exact current accepted source is
current, a revision mismatch is stale, and an active correction or missing
meeting/segment makes the evidence unavailable.

Creating or linking a topic validates one exact current proposal and publishes
topic, alias, evidence, and any explicit merge atomically. Linking creates a
distinct observed child before redirecting it to the selected active root, so
its source evidence survives a later split. Merge and split are explicit
application commands: storage appends one immutable `topicIdentityEvent` and
changes only the source topic's current redirect. Alias lookup resolves through
redirects to an active root, while reads over a merged family retain every
historical evidence row in source chronology. There is no generated proposal
producer, taxonomy, decision continuity, graph database, background projector,
sync/export envelope, CLI, or MCP surface in this schema.

Stable proposal and identity-event IDs make confirmation retryable. A newly
confirmed proposal must reference the exact current accepted segment and
transcript revision. Once its immutable evidence exists, an exact retry replays
the persisted identity/content before consulting mutable source state and
derives the returned availability from the current meeting. Identity reuse with
different content is rejected atomically.

Schema v26 adds confirmed decision continuity without moving generated summary
evidence into user truth. `summaryDecisionEvidence` remains the authoritative
read-only observation source. Initial confirmation validates its exact rendered
bullet, complete current accepted segment set, transcript revision, and absence
of active corrections; one transaction then inserts the stable decision
projection, immutable source/evidence snapshot, and first `confirm` event.

Later explicit source confirmation may attach another current generated
observation from another meeting while preserving both observed wordings and
the original confirmed statement. Exact retries replay persisted identities and
derive current/stale/unavailable evidence from authoritative meeting state.
Meeting, summary, generated-decision, and segment identifiers have no ownership
foreign key from the source snapshot, so physical source purge does not erase
the explanation.

An explicit supersede or reverse command requires both target and successor to
remain confirmed. It appends one terminal event to the older target and updates
that projection atomically; the event names the successor UUID. Self-relations,
second terminal transitions, foreign confirmation sources, lifecycle/projection
drift, and identity reuse with different content fail closed. This schema adds
no automatic discovery, background projector, app/Ask composition, sync/export
envelope, CLI, MCP, or graph engine.

### Durable Meeting Memory Graph projection (D273)

Schema v27 adds a rebuildable typed adjacency projection over those confirmed
entities. It reuses `derivedMaintenanceSource` and `derivedMaintenanceJob`
under the independent `meeting-memory-graph` kind. Relevant authority triggers
advance only that source generation and upsert one cursor per affected typed
scope, so invalidation storage is bounded by authority identities rather than
mutation count. Segment writes do not invalidate the graph: relationship
topology comes from speaker, topic, decision, and commitment authority, while a
meeting revision change remains the correction boundary.

Profile changes clear only the disposable edge tables and coalesce a full
scope rebuild without deleting a newer cursor. Every bounded batch validates
the exact graph job kind, lease owner, unexpired lease, profile, and claimed
source generation inside the same transaction that replaces edges and settles
cursors. Projection high water advances only when no cursor through that
generation remains. A snapshot is available only when profile, source
generation, and an empty cursor set all match; partial or stale output fails
closed. Meeting-topic edges resolve immutable observed evidence to the current
live topic-family root. Topic-scope projection has one focused store owner: it
resolves the family root and members once, clears the disposable family edges,
then publishes meeting-topic, topic-question, and explicit decision-topic
edges in deterministic order inside the existing batch transaction. Exact
evidence, revision availability, and lifecycle state stay authoritative in
their original tables.

D360 adds no schema and does not advance the graph source generation. Generic
derived-operation identity remains `(kind, target profile, source generation)`,
but graph admission may return that exact row from `succeeded` or `cancelled`
to `pending` when the same write transaction proves the target projection is
still unsatisfied. It preserves job and operation identity, clears the prior
attempt/lease/timing outcome, and starts a fresh bounded attempt lifecycle.
Pending and running work retain kind-wide lease exclusion; `failed` remains
terminal so a profile loop cannot bypass retry bounds. Semantic maintenance
does not opt into this policy. A profile-reset batch clears every disposable
edge table, including decision-topic edges, and reseeds every authoritative
scope before any snapshot can become ready.

D274 adds no schema. `meetingMemoryTimeline` first requires the D273 profile,
source generation, and empty invalidation cursor to agree, then performs the
complete read in one SQLite snapshot. Topic UUIDs resolve to their current live
root. Related meetings are deterministic by start time and UUID; the requested
or latest through meeting must have one immediate prior related meeting.
Candidate decision, commitment, question, and blocker identities are SQL-bounded,
result overflow is explicit, and all presentation items are sorted newest first
with UUID tie breaking.

Graph rows supply identity joins only. Decision, commitment, question, and blocker
continuity are loaded from their authoritative tables; every candidate source is checked
against the current live meeting revision and exact final accepted segments
with no active correction. When several same-meeting sources exist, current
evidence is selected before stale or unavailable alternatives. Missing or
deleted material is unavailable, revision drift is stale, and a result with no
servable items returns a typed evidence abstention when such omissions exist.
Person reads join only current `commitment-person` ownership for fact output;
participant edges merely establish related meeting chronology. The read adds no
cache, FTS/vector write, graph database, generated authority, sync/export
payload, CLI, or MCP surface. Commitment confirmation can use its exact source.

Schema v28 adds optional `sourceTranscriptRevision` to each non-confirm
`commitmentEvent` and an ordered, immutable
`commitmentEventEvidenceSegment(eventID, segmentID, ordinal)` table. The table
intentionally has no segment foreign key: transcript purge makes historical
evidence unavailable instead of rewriting append-only user truth. Store writes
validate one live meeting revision and unique final accepted segments without
active corrections before inserting the event, its evidence, and the updated
projection atomically. A database trigger repeats the current-evidence check at
the persistence boundary, and row updates are rejected.

The format-3 `CommitmentContinuityEnvelope` is a database-record-independent,
canonically ordered replay representation with explicit `me`, `person`, and
`unassigned` ownership plus optional event evidence. Its decoder continues to
accept formats 1 and 2, so prior source-meeting-only lifecycle events remain
exact legacy truth; they are loadable but cannot be served as evidence-backed
timeline changes. It never guesses a local-user assignment. Exact replay is
idempotent; identity reuse with different content fails closed. Imports
require referenced meetings, notes/action items/evidence, and people to exist
locally with exact identities before any row is inserted. This boundary does
not add the envelope to meeting
bundles, the CloudKit meeting replica, CLI, MCP, or a user-facing import/export
surface.

Schema v29 adds explicit question authority without copying generated
open-question or Apuntador material. `meetingQuestion` stores one stable
user-reviewed wording, current root topic, exact opening meeting/revision and
primary segment, current projection, and latest event identity. Ordered opening
evidence lives in `meetingQuestionEvidenceSegment`. Resolve, reopen, and dismiss
append one immutable `meetingQuestionEvent` with its own exact source revision
and ordered `meetingQuestionEventEvidenceSegment` rows. Core and SQLite enforce
legal chronological transitions; the event trigger projects status atomically.
Opening and event evidence must be unique current final accepted segments with
no active correction. Exact source identities intentionally survive source
purge and then hydrate as unavailable.

The same migration extends the graph v2 profile with disposable
meeting-question and topic-question edges. Opening or tombstoning a question
invalidates its source meeting and topic. Event insertion invalidates only that
event's evidence meeting because a state transition cannot change topic
membership. Status-only parent projection updates schedule no graph work. A
meeting edge exists only while its source meeting remains live; the topic edge
resolves to the current root. Topic timelines use those edges only for bounded
candidate identity and rehydrate every opening or transition from authoritative
question rows plus exact current evidence in the same snapshot. Person
timelines expose question kinds as unsupported rather than deriving an owner.
This schema adds no blocker relation, generated promotion, bundle/CloudKit
format, UI, Ask, CLI, or MCP surface.

Schema v30 adds explicit decision-to-commitment blocker authority. One stable
blocker row links one confirmed decision and one confirmed commitment, owns an
exact opening meeting/revision/primary segment, and starts active. Ordered
opening evidence lives in `decisionCommitmentBlockerEvidenceSegment`. Clear and
reopen append immutable `decisionCommitmentBlockerEvent` rows with separate
ordered `decisionCommitmentBlockerEventEvidenceSegment` evidence and project
the current status atomically. Core, the Store transaction, and SQLite triggers
all reject illegal chronology, stale/duplicate/corrected evidence, inactive
confirmation endpoints, and reopen attempts whose endpoints are no longer
confirmed and live. Exact retries replay persisted authority; identity reuse
with different content fails closed.

The migration compiles graph profile v3 with disposable meeting-blocker and
decision-commitment-blocker tables. Every live opening or transition evidence
meeting remains connected after a clear, and the stable endpoint relationship
remains projected while the authority and endpoints are live. Status changes
therefore neither filter topology nor enqueue a rebuild; deletion and evidence
membership do. Timeline reads use graph rows only for bounded candidate UUIDs,
then rehydrate authoritative opening or transition state and exact current
evidence. `activeDecisionCommitmentBlockers` is a separate bounded serving read
that requires active blocker status plus confirmed live endpoints. Evidence
identities have no meeting or segment foreign key, so source purge preserves
history while hydration reports it unavailable. This schema adds no generated
promotion, bundle/CloudKit format, UI, Ask, CLI, or MCP surface.

D278 adds no schema. `commitmentBlockerFacts` requires the current graph profile
to be ready, confirms the requested commitment is live, and selects only
explicit active blocker UUIDs through
`meetingMemoryGraphDecisionCommitmentBlocker`. The candidate window is bounded
independently from the caller-visible page. Storage then reloads blocker,
decision, and commitment authority plus current accepted commitment/blocker
segments in the same read snapshot. Stale or unavailable candidates are
filtered before the visible limit; omission counts, `hasMore`, and the typed
candidate-budget abstention prevent a bounded scan from claiming completeness.
The graph supplies topology only and is never returned as source evidence.

D279 also adds no schema or runtime reader. Its package-test adapter creates a
fresh in-memory Store for each of the six canonical blocker cases and uses only
public authority writes before leased graph projection and the ApplicationKit
query. Exact returned fact/evidence identities must match the fixture, while
the unsupported-causality case must abstain. The fixture and generated
association distractors are never imported into product storage.

D280 adds no schema. `topicFirstDiscussion` resolves an exact live topic UUID
to its current family root, then uses sorted authoritative
`TopicMeetingEvidence` to choose the earliest meeting and segment before any
graph lookup. The ready `meetingMemoryGraphMeetingTopic` projection must contain
that exact root/meeting edge; it is a consistency check, not chronology or
evidence authority. Exact accepted transcript hydration occurs in the same
SQLite read snapshot. The returned heterogeneous graph fact uses a typed topic-
evidence ID, canonical topic and meeting entities, and exact segment navigation.

An unavailable or stale earliest authority row causes abstention even when a
later mention is current. A missing edge in an otherwise ready projection is a
typed inconsistency. The package-test conformance adapter maps all six canonical
first-discussion cases through public meeting, segment, topic-confirmation,
graph-maintenance, and ApplicationKit APIs. It persists the separate distractor
topic and creates staleness through public meeting replacement; it imports no
GRDB and performs no direct authority write. Ask, topic discovery, sync/export,
CLI, MCP, UI, and graph scale evidence remain outside this slice.

D281 adds no schema. `personCommitmentFacts` validates a `1...100` result
limit, requires a ready projection and a live exact `PersonID`, and compares
the complete authoritative count of current confirmed person-owned commitments
with the matching commitment-person edge count. A partial derived set is a
typed inconsistency even if some candidates remain. The graph then supplies
only a fixed newest-first candidate window.

The same SQLite read snapshot rehydrates each complete commitment continuity
envelope and rechecks current status, exact typed assignee, title, and source.
An unchanged assignment requires its original exact accepted source; a changed
assignment additionally requires the latest matching reassign event and exact
event evidence, which becomes primary navigation. Stale, unavailable,
corrected, completed, dismissed, unassigned, self-owned, other-person, and
non-segment-backed work is excluded before the visible limit. The result is a
typed person-to-commitment fact page with explicit overflow and omitted-source
counts. D282 does not change this storage contract or schema: ApplicationKit
performs exact normalized-alias candidate lookup and admits only one exact
`PersonID`; missing and ambiguous names abstain before this method runs. A
public-only package adapter now maps all six canonical person-commitment cases,
including both distinct Alex records, without direct database access. Ask,
alias extraction, sync/export, CLI, MCP, UI, and scale evidence remain outside
this slice.

D283 also adds no schema or storage query. The local Ask graph adapter delegates
only already-resolved exact requests to these existing ports and preserves
their typed results; transcript retrieval remains an independent lane.

D284 adds no schema. Exact person/topic alias resolution still uses existing
read-only candidate methods, but the resolved half-open occurrence/status
filter enters the exact source-backed query before candidate selection. Blocker
confirmation time and person commitment occurrence time are constrained in SQL
before ordering and limiting. Topic evidence chronology is batch-loaded and the
earliest occurrence inside the requested range is selected without N+1 reads.
Authoritative hydration rechecks every admitted candidate; incompatible fixed
statuses and complete constrained misses return `no-matching-facts`. No filter
writes identity or graph state.

Schema v21 adds an empty `commitmentReviewDecision` table keyed to the existing
immutable generated `ActionItem`. It persists only reversible user treatment:
`dismissed`, or `deferred` with a revisit date strictly after the update time.
It does not inspect action-item text, synthesize candidates, copy evidence,
infer an owner, or extract a deadline. Reads reconcile active rows and any
confirmed commitment against action items from the newest live summary in one
bounded database snapshot; older regenerated sources retain no inherited
feedback. A commitment confirmed to a person carries that person's live
preferred name (`assigneeName`, nil once the person is removed), so Meeting
Detail names an owner who never spoke in the meeting; the observation tracks
`person` for renames (D687).

D265 adds no schema or index. Its review-queue projection reads one coherent
snapshot with at most two SELECT statements independent of the number of roots:
the first chooses at most 100 pending generated action items, and the second
ranks at most 20 live evidence rows per selected source. Whole-library and
duplicate-free exact-meeting scopes share the same query; exact scope is capped
at 50 meeting identities, and an empty exact scope performs no SQL.

Only ended live meetings and action items from each meeting's newest live
summary across every recipe qualify. Roots must be open, have nonempty typed
evidence, and remain unconfirmed. Dismissed and future-deferred review decisions
are excluded against the concrete review date supplied by ApplicationKit; due
deferrals sort before new post-meeting work. With `deferredAfter` the same
query instead selects only deferrals whose revisit date is after that instant,
soonest first, for Radar's due-date board (D680). A window count exposes root
truncation. Missing or tombstoned evidence makes the complete source
unavailable, revision drift makes it stale, and the bounded segment prefix is
reported separately from the exact evidence count. Exact owner hints require a
live canonical `PersonID`; no due date is derived. The projection is read-only
and remains outside bundle, CloudKit, CLI, MCP, and app composition.

Local confirmation and compatible continuity replay tombstone matching review
feedback in the same transaction that inserts confirmed continuity. A unique
partial index on generated-action source identity prevents one action item from
confirming multiple commitments. The migration deliberately does not
deduplicate legacy rows: no product confirmation surface existed before v21,
so an impossible duplicate fails migration rather than being guessed away.
Review feedback is not yet part of bundles, the meeting CloudKit aggregate,
CLI, MCP, or any user-facing import/export contract.
Meeting replay preserves local dismissed, deferred and cleared review records
inside its replacement transaction when their immutable summary and action
identities survive. Deleted summaries/actions do not regain feedback, and a new
summary cannot inherit it by reusing an action ID. This preservation changes no
transport payload or confirmation authority.

Schema v22 adds `assigneeKind` to the current commitment projection and its
assignment events. Legacy rows with an exact person become `person`; all other
legacy owners become `unassigned`. The migration performs only that controlled
backfill before restoring immutable-history enforcement. Insert/update triggers
then require `person` to carry exactly one canonical ID and require `me` and
`unassigned` to carry none. The migration does not infer self or extend any
sync/export surface.

`ManageMeetingCommitmentInbox` owns the commitment-inbox product commands. Its
`MeetingCommitmentReviewRepository` adapter delegates to the existing atomic
Store operations for confirm, link, dismiss, defer, and restore; SwiftUI never
receives a Store or record type. The current visual confirmation surface uses
confirm and review operations while link remains reserved for later adoption.
Confirmation therefore
reuses current-evidence, exact-person, unique-source, and feedback-tombstone
validation instead of duplicating those rules in presentation. The UI may
collect edited wording, explicit self/person/unassigned ownership, and a
user-entered due date, but StorageKit still accepts them only through the
confirmed aggregate boundary.

`linkCommitmentSource` is the D243 append-only cross-meeting boundary. It
accepts only an existing open commitment and a generated action item that is
still in the expected meeting's newest live summary, has current direct
same-meeting evidence, has not backed any confirmed commitment, and comes from
a meeting not already represented in the target. One transaction appends the
immutable source/evidence rows and tombstones source-bound review feedback. It
does not insert a lifecycle event or update the commitment projection, title,
owner, due date, or projection timestamps. A regressed proposed timestamp is
advanced by one millisecond beyond the latest source or lifecycle timestamp so
the append remains canonically ordered across return and reload. No migration
is required. The
application repository exposes this command for later presentation adoption,
but no UI invokes it yet. D244's pure Core scorer consumes bounded target
snapshots supplied by a future adapter; it does not open this Store or call the
link command.

`commitmentRadar(_:)` is the library-global continuity read boundary. One GRDB
snapshot performs at most four set-based SELECT statements regardless of root
count: a bounded root page, bounded oldest-first sources, bounded newest-first
events, and exact names for referenced people when any exist. It never calls a
Meeting Detail aggregate per row. Root pages are limited to 200; source and
history material are independently limited to 20 per commitment, with exact
total counts and explicit truncation flags. Each source and history row retains
its durable identity plus optional source-meeting title and availability for
navigation.

ApplicationKit supplies concrete calendar boundaries. Storage filters overdue
as an open due date before `dayStart`, due soon as an open due date in
`[dayStart, dueSoonEnd)`, no date as an open commitment with no due date, and
due from today as an open due date on or after `dayStart` (Radar's due-date
board, D680), earliest first.
The latest immutable event distinguishes new, unchanged, completed, and
reopened activity. The read fails closed when current status disagrees with that
event instead of converting corruption into a label. Dismissed and tombstoned
roots are excluded. This query adds no schema migration, model call, inferred
owner/date, sync/export field, reminder, CLI, or MCP contract.

`make commitment-radar-benchmark` exercises that exact Store boundary in
Release mode without opening the user database. For each canonical corpus it
creates a fresh in-memory store, inserts 1,000 or 10,000 synthetic confirmed
commitments outside the timed interval, performs one warm read, and measures
five stable reads of a 100-root page. A synthetic exact person intentionally
keeps the optional name lookup active, so the benchmark proves the maximum
four-SELECT shape instead of a cheaper all-unassigned path. The gate fails if
output identity changes, statement count differs from four, or nearest-rank
p95 exceeds 100 ms. On 2 Aug 2026 the arm64 reference host measured 4.06/4.25
ms p50/p95 at 1,000 rows and 25.10/25.27 ms at 10,000. The schema-v1 report is
aggregate-only and carries no domain identity, text, or database path.

`appendTranscriptCorrection` canonicalizes timestamps to persisted
milliseconds, validates portable history plus current meeting/revision/targets,
meeting-local speakers, complete splits, adjacent same-speaker/channel merges,
and globally unused generated identities, then inserts the parent, ordered
targets, and typed payload in one transaction. Repeating the exact event is
idempotent; identity reuse, stale or overlapping edits, malformed payloads, and
branched supersession write nothing. `transcriptCorrectionHistory` always
returns tombstones, and `tombstoneTranscriptCorrection` is the only mutable
operation. Product undo appends a restore event. The strict transport-neutral
format-1 envelope exposes domain values rather than database records. Parent-
only insert/update/delete triggers advance the meeting sync journal once per
logical correction; child rows are transaction-internal and do not inflate its
generation. D231 adds an atomic multi-event append for independent text and
speaker lanes: every staged event is validated against one evolving history,
duplicate IDs or any invalid later event roll back the complete batch, and exact
retries remain idempotent after timestamp canonicalization. D232 reuses the same
immutable rows for split, merge, suppress, and restore. Suppression never
tombstones a source segment, and restore remains retained while releasing its
target from active correction ownership. Persistence independently rejects
foreign-meeting or nonaccepted targets and requires merge targets to remain
ordered, contiguous, same-speaker, same-channel, and time-monotonic.
Correction persistence separates those write-side rules from strict reading:
one read owner fetches the parent and child rows in bounded groups, validates
ordered targets and parts, decodes every typed payload, and reconstructs
portable events before complete-history validation. Malformed persisted state
fails closed through privacy-safe storage errors.

Corrections never write `segment`, so the batch reads the meeting's accepted
transcript once and passes that snapshot to the validator instead of
re-reading it per event; the single-event replica-merge path keeps its own
read (D503).

D233 derives one effective correction revision from immutable history inside the
same database snapshot. Append, tombstone, and format-2 sync replay compare the
before/after revision; an idempotent retry or history rewrite with the same
effective overlay does nothing. A change cancels only pending/running `summary`
and `index` jobs with `processing.input.superseded`, preserves transcription and
diarization work, and advances `semantic-corpus` source generation once so a
restore can resume background indexing. Timestamps remain monotonic with the
meeting, affected jobs, and existing semantic-maintenance source even when an
older correction arrives through sync replay.

Two SQL predicates now split the correction boundary by lane (D313). Evidence,
continuity, and identity projections keep the strict predicate: any active
correction — including a speaker change, which alters who said it — excludes
the accepted row. The search lane (FTS, semantic reads, embedding candidates,
vector publication) uses the text-affecting predicate instead: only
`replaceText`, `split`, `merge`, and `suppress` exclude a row, so a
speaker-only correction no longer hides its unchanged text or embedding.
Text-replaced segments serve their corrected text from the v33
`segmentCorrectedText` projection — at most one row per segment (the active
replacement, resolved by `SegmentCorrectedTextProjection` over
`effectiveCorrections`), FTS-mirrored by GRDB triggers, refreshed inside every
transaction that changes correction state or the accepted revision (append,
tombstone, replica merge, sync replay, refine, re-transcription; sync replay
refreshes unconditionally because hard-deleted segments cascade the rows away
even when the correction fingerprint is unchanged), and backfilled by the v33
migration itself. The same refresh owns v36's sparse
`transcriptCorrectionSearchState`: accepted readings have no row; an active
overlay stores only its accepted revision and opaque correction revision.
`search` unions accepted, replacement, and structural text lanes under one bm25
ordering with query-time revision and correction fences. A source segment can
never serve from accepted and corrected/structural lanes simultaneously.
Replacement identity stays the accepted segment; split parts use part UUIDs,
merges use correction UUIDs, and every result carries ordered accepted
`sourceSegmentIDs`. Restored rows become eligible again.
Summary and Apuntador publication
now require exact current accepted-transcript and correction revisions from
the linked `GenerationRun`. Summary cache lookup applies the same requirement,
and malformed provenance fails closed. Schema v36 adds only the sparse derived
lineage needed by bounded Spotlight reads; the existing history and
generation/maintenance tables remain the authority.

### Correction-aware semantic lanes (D330/D334)

Schema v37 adds nullable `embedding` and `embeddingFingerprint` columns to the
disposable `segmentCorrectedText` row. The accepted vector remains on
`segment`, so restore re-exposes immutable accepted material without a model
call. Projection refresh preserves a corrected vector only when correction ID,
accepted transcript revision, corrected text, and language match exactly;
source drift deletes the derived value with the old projection row. Schema v38
stores the same derived fields on structural results and preserves a vector
only while result identity, correction, revision, kind, text, language, and
timing match exactly. Profile invalidation clears incompatible accepted,
replacement, and structural vectors.

`segmentsNeedingEmbeddings` returns one current accepted, replacement, split-
part, or merge result and rejects non-positive limits before SQL. Replacement
and structural candidates carry their correction ID; structural candidate IDs
are the visible part/merge result UUID. `storeEmbeddings(_:for:profile:)`
publishes only while projection, terminal correction event, sparse correction
state, meeting revision, live accepted source relations, exact text, missing-
vector state, and profile contract agree. Superseded, conflicting, restored,
stale, deleted, or unfenced work is a content-free skip. The existing `NULL`
vector remains the only durable maintenance cursor and the existing semantic
source generation/lease remains the only scheduler identity.

Exact semantic retrieval performs one correction-vector `EXISTS` probe in the
same read snapshot. With no current replacement or structural vector it retains
the established accepted-only streamed scan and ordering. Otherwise one ordered
`UNION ALL` stream scores accepted, replacement, and structural rows once per
query batch. Authoritative materialization revalidates the same current source,
returns replacement text under accepted identity, and returns split/merge text
under structural result identity plus accepted provenance. Suppress remains
absent and restore re-exposes cached accepted vectors. Storage ownership is split
between `MeetingStore+Search.swift` (FTS),
`MeetingStore+SemanticEmbedding.swift` (maintenance/publication), and
`MeetingStore+SemanticSearch.swift` (retrieval/projection). The separate D210
identity-only research projection remains accepted-only: because its value has
no correction UUID/revision, an active replacement is omitted rather than
rehydrating a stale derived rank against different text.

D235 proves the correction transaction's crash boundary with an injected
`BEFORE UPDATE` abort on the semantic-maintenance generation. An append that has
already inserted its typed event still rolls back the event and children,
meeting sync generation, accepted-only job changes, FTS eligibility, and
semantic source generation. The same quality boundary redelivers a blocked
remote correction before and after transport-state relaunch and requires one
unchanged deferred payload and one blocked outgoing attempt. Three compatible
device histories converge under different merge associations; no schema or
last-writer-wins rule is added.

Schema v6 is an additive foundation (D36). Existing meetings migrate to
`ready`, revision zero, and no processing error. The migration does not inspect
the filesystem or synthesize `audioAsset` rows, so `Meeting.audioDirectory`
remains the authoritative product audio reference for legacy and new meetings.

Schema v7 is an additive privacy-evidence migration (D75). It creates no event
for historical activity and never reads meeting content. Instead, one persisted
coverage timestamp lets new meetings claim complete tracked history while
legacy meetings disclose that only later activity is covered. Event constraints
admit only the known operations/scopes/classifications/consents; the runtime
additionally requires an existing meeting, non-empty host/provider, and exact
host/provider equality, then recomputes conservative scope from the host. A
malformed, falsely local, or unowned event writes nothing.

Schema v8 is an additive human-memory migration (D86). It creates empty
`person`/`personAlias` tables, adds nullable indexed `speaker.personID`, and
rewrites no existing name, cast, transcript, biometric file, or meeting. The
foreign key uses `ON DELETE SET NULL`, while aliases cascade with their person.
Alias source/confidence constraints reject unknown evidence and non-finite or
out-of-range confidence. Exact alias lookup permits several live people with
the same normalized name; ambiguity is product truth, not a migration error.

Schema v9 is the additive typed-evidence migration (D87). Existing summaries
gain no synthetic claims. Saving a new claim and immutable summary is one
transaction: exactly one overview claim is allowed; its segment IDs must be
nonempty, unique, live, and owned by the same meeting; any supplied source
revision must equal the meeting; Storage stamps the current revision. Physical
segment deletion nulls the link so absence stays visible. Refine tombstones the
old transcript and advances the meeting revision, making older claims stale
without deleting immutable history. A current claim with any null, missing, or
tombstoned segment is wholly unavailable rather than partially navigable.

Schema v10 is the additive current-feedback migration (D88). Existing claims
gain no synthetic assessment. A live row is either unsupported with no text or
a correction containing 1–2,000 trimmed Unicode scalars.
`setSummaryClaimFeedback` accepts only the claim owned by the newest live
summary across every recipe; a newer snapshot makes an in-flight write fail
instead of changing hidden history. Replacement updates the same child row.
Clear first sets `correctionText` to NULL and then tombstones the row,
preserving nonsensitive future-sync evidence without retaining private
free-form text. Generated summary saves reject feedback; validated bundle
import is the explicit portable insertion boundary.

Schema v11 is the additive decision-evidence migration (D89). It deliberately
does not widen the schema-v9 one-overview table. The immutable summary
transaction parses Markdown through `SummaryMarkdownOutline`, rejects duplicate
decision IDs or rendered section/bullet positions, requires every coordinate
to address a real bullet, and reuses the same nonempty unique live
same-meeting-segment and source-revision validation as overview evidence. The
database stamps the current meeting revision. Link order is durable and a
physical segment deletion sets the link null, making the whole decision source
unavailable rather than partially navigable.

Schema v12 is the additive action-item-evidence migration (D90). Existing
tasks gain no synthetic provenance. A new evidence aggregate must target one
unique action-item ID in the same `SummaryDraft`; IDs and targets cannot
repeat. The summary transaction reuses the nonempty unique live
same-meeting-segment and revision validation from overview/decision evidence,
then stamps the current meeting revision. Toggling `actionItem.isDone`
updates only the task row, so its evidence identity and links remain stable.
Physical segment deletion sets a link null and makes the whole task source
unavailable rather than partially navigable.

Schema v13 is the additive Apuntador-card-evidence migration (D91). Existing
cards gain no synthetic evidence. One optional aggregate must target its card,
contain nonempty unique question links, contain unique answer links, and
reference only live segments from the same meeting. Storage stamps the current
transcript revision in the same transaction as the card. Question and answer
ordinals are independent; one segment may legitimately appear in both roles.
Physical segment deletion sets only the affected link null and increments that
role's unavailable count on read. Replacing a card with evidence `nil` deletes
the prior evidence child instead of retaining obsolete provenance.

Schema v14 is the additive transport-independent sync-admission migration
(D92). It creates an empty `meetingSyncState` table and 48 transactional
triggers; it never backfills an upgraded offline library. `meeting`, `speaker`,
`segment`, `summary`, `actionItem`, `contextItem`, `companionCard`, current
claim feedback, and all typed evidence parents/links coalesce into the owning
meeting row. `UPDATE` triggers compare portable `OLD` and `NEW` values with
SQLite's null-safe `IS NOT`, because GRDB whole-row saves may include unchanged
columns. Audio paths, embeddings, generation-run links, canonical-person
links, jobs, receipts, model/provenance state, audio, secrets, and voiceprints
are excluded.

`markMeetingsForInitialSync(after:limit:)` is the only initial-seed boundary.
It reads UUID-ordered meeting identities after an opaque cursor, marks one
bounded batch transactionally, and returns the final identity plus completion
state. Replaying a committed batch before the transport cursor is published is
idempotent: an already-pending generation is not incremented again, while a
fully acknowledged aggregate receives a new generation. This closes the
cross-store crash window without adding a schema table or mixing CloudKit state
into StorageKit.
`pendingMeetingSyncChanges(limit:)` returns bounded content-free state, and
`acknowledgeMeetingSync(_:)` advances only the generation actually sent. If a
local edit creates N+1 while N is in flight, acknowledging N leaves the row
pending. Invalid limits, future generations, and unknown identities fail
closed. The table has no meeting foreign key, so `purge` can delete every
meeting-owned row while its final deletion state survives. All trigger writes
share the aggregate transaction and therefore roll back with it. This version
contains no CloudKit/CKSyncEngine state, transport, account behavior, conflict
resolver, audio sync, SyncKit product, iOS target, or UI.

Band 6B1 adds no schema migration. `meetingSyncEnvelope(for:sourceDeviceID:)`
reads one journal row and its complete live portable aggregate in the same
snapshot, requiring the requested generation to remain the newest pending
generation. The versioned envelope contains source device, generation, change
time, and either deletion or text-first aggregate mutation. Meeting aggregate
format 2 contains the root, observed speakers, ordered transcript, every live
immutable summary version with action items/typed evidence/current claim
feedback, notes, Apuntador cards/evidence, and complete canonically ordered
transcript-correction history. It clears the local audio directory and canonical
person link and has no audio asset, embedding, generation run, job, receipt,
model, secret, or voiceprint type. Format-1 decoding remains supported and
cannot carry corrections.

Synced summary evidence (claims, decisions, sections, action items) and
Apuntador-card evidence keep the transcript revision they were written from. A
tail trim raises the meeting's revision without rewriting earlier evidence, so
replay accepts any revision from 0 through the meeting's own and stores it
unchanged; older evidence then reads as stale on both Macs. A newer or negative
revision is refused. Rewriting the current summary, for a speaker rename or an
undone automatic name, carries its evidence forward under the same rule. Newly
generated or saved evidence and bundle imports still require the current
revision. Replay also still refuses evidence whose segment is absent from the
aggregate.

`applyRemoteMeetingSyncEnvelope(_:)` validates format, identity, ownership,
uniqueness, evidence completeness, immutable-summary identity, portable
correction history, immutable correction material, and monotonic tombstones
before one write transaction. With no unsent local generation, it replaces
portable rows and v2 correction history, preserves matching local paths/person
links/embeddings/provenance, preserves local corrections for a legacy v1
aggregate, and advances trigger-created generations to acknowledged before
commit. A live remote aggregate normally returns `localChangePending` when
local work is unsent. D234 narrows that rule for format-2 correction history:
when the complete accepted segment base matches, disjoint correction lanes
union transactionally and advance the local journal to a new converged
generation; competing lanes or an incompatible accepted base return a typed
correction conflict without changing rows. Matching event IDs require immutable
equality, and a tombstone wins only through the existing monotonic transition.
Remote deletion is deliberately privacy-dominant, soft-deletes instead of
purging, settles the journal, and reports the discarded generation. Invalid
relations and immutable collisions roll back. Only deterministic replica-merge
and correction-history validation failures are classified as correction
conflicts; unrelated database or storage failures propagate as typed failures
and roll back. CloudKit/account/retry behavior remains absent from StorageKit
(D93/D234).

Band 6B2 does not change schema v14 or move transport authority into StorageKit.
IntegrationsKit separately protects account-scoped consent/seed policy, opaque
CKSyncEngine/system fields, exact attempts, retries, replay cursors, and fetched
deferrals. Its coordinator calls only the bounded projection,
acknowledgement, and remote-replay APIs above. A thin CloudKit delegate cannot
write GRDB or define conflict semantics directly. This separation keeps the
portable journal usable by another transport and ensures account switches do
not rewrite meeting content (D94/D95).

Band 6C1 adds one read-only, content-free observation above the same schema:
`meetingSyncJournalStatus()` and `observeMeetingSyncJournalStatus()` publish
only the pending row count and newest change timestamp. They never project a
meeting title, transcript, speaker, summary, or identifier. The IntegrationsKit
lifecycle combines this signal with its separately protected transport state;
StorageKit still has no CloudKit import or account policy. Pausing or removing
this device through that lifecycle never changes meeting rows. Remove-this-
device clears only IntegrationsKit transport metadata and protected payload
files (D96).

Band 1 slice 1B adopts the first v6 workflow surface. `AudioAssetID`,
`AudioAsset`, and `AudioAssetRecord` map typed channels and strict health
states. `MeetingStore.beginRecording` inserts one `recording` meeting plus all
pending capture assets in a single transaction before sources start;
`audioAssets(for:)` exposes them only through a live meeting root.

Slice 1C reserves `<audioDirectory>/<channel>.partial.caf` and introduces
`MeetingStore.installCapturedSnapshot`. After filesystem publication, this one
transaction verifies that the live recording shell is untouched and the asset
IDs/channels/creation timestamps exactly match their pending reservations. It
then advances the meeting to `captured`, updates published assets with complete
CAF/checksum/level/health metadata (or explicit metadata-free missing/pending
state), and inserts the provisional live cast/transcript, notes, and Apuntador
cards. A changed shell, preexisting transcript/generated child, malformed finalized
metadata, final-path uniqueness collision, or child insert failure rolls the
entire transaction back. GRDB persists `Date` as UTC text with millisecond
precision; shell `startedAt` and asset `createdAt` therefore match by their
exact canonical database values. Raw submillisecond `Date` equality is never
used as a stronger, non-durable identity constraint.

Explicit live inputs now commit before this snapshot boundary through
`PersistRecordingInput`. Existing context rows and tombstones are authoritative;
Stop inserts only missing snapshot identities and recovery preserves accepted
context even with an empty snapshot payload. Transcript and generated children
retain their untouched-shell protection. See canonical live-input acceptance
below for mutation fences and no-audio recovery.

D43 extends this boundary with `installCapturedSnapshot(_:enqueue:at:)`.
Normal Stop supplies the exact initial diarization request when live captions
are complete, or D70's exact initial transcription request when captions are
empty/degraded but finalized audio is usable. The same transaction installs
captured content, inserts that immutable-key job, and derives `processing`. A
job constraint/write failure therefore rolls the snapshot and job back
together; package tests inject that failure and verify the original recording
shell plus pending reservation remain untouched.

D127 preserves that atomic boundary while making rejection recovery ordered
and finite. ApplicationKit submits the exact full snapshot one additional time
for a transient Store failure. A repeated rejection may submit a core snapshot
that retains transcript, cast, notes, and only Companion cards with valid
provenance; then an audio/notes snapshot with exact complete-transcription work;
then canonical `capture.publication.failed` or
`capture.snapshot.persistence.failed` needs-attention projections. StorageKit
does not special-case or partially accept any rung: every request still passes
the same reservation, child, provenance, job, and lifecycle invariants in one
transaction. Generated cards cannot enter without their successful run.

Slice 1D-a maps `processingJob` through strict `ProcessingJobID`, open typed
kinds, states, requests/failures, and `ProcessingJobRecord`. One enqueue
transaction inserts each `(meetingID, kind, inputFingerprint)` only once and
derives the aggregate lifecycle; re-enqueue returns the original row without
changing its execution policy or reviving terminal work. Workers claim only
supported kinds from live meetings, ordered by priority and due time, and every
heartbeat/success/failure write requires the same unexpired owner lease.
Progress is monotonic, retry delay is durable in `notBefore`, and repeat-safe
expired-lease recovery either returns work to pending or exhausts it. Active
jobs keep the meeting `processing`; after active work ends, failure yields
`needsAttention` and otherwise terminal work yields `ready`.

Intentional suspension is a separate owner-fenced transition (D190). It returns
the running job to pending, resets non-resumable progress, clears lease and
error fields, and refunds the claim attempt. Repeated policy cancellation
therefore cannot consume `maxAttempts`; only an expired running lease records
`processing.lease.expired` or `processing.lease.exhausted` during launch
recovery. A stale owner or repeated suspension is rejected as lease loss.
ApplicationKit stops that drain invocation after the transition, preventing an
immediate reclaim while the cancellation policy is still active.

The first 1D-b2b control-plane unit adds owner-leased cancellation and scheduled
wake discovery. Cancellation records a terminal reason without claiming an
artifact exists; because it represents intentionally degradable or superseded
work, it does not make the aggregate fail. `nextScheduledProcessingDate`
returns the earliest wake across pending `notBefore` retry dates and running
`leaseExpiresAt` deadlines for explicit worker capabilities. A deadline equal
to or earlier than the scheduling timestamp returns that timestamp, closing
the gap when work becomes due after the final empty claim. It excludes deleted
meetings, exhausted pending attempts, and pending work with no retry date;
intentional suspension therefore waits for a new signal instead of looping on
an immediate wake. A running final attempt remains eligible so expiration can
publish exhaustion. The focused scheduling owner also performs repeat-safe
expired-lease recovery; claim invokes that recovery in its own write before
selecting due work, so a lease that expired after launch is still reclaimed.

Slice 1D-b1 adds `installRecoveredCaptureAssets`, a repeat-safe transaction
for the filesystem/SQLite Saga. It replaces the exact pending reservation set
with fully validated published/missing evidence, preserves immutable asset
identity and ownership, rolls the entire update back on any conflict, and
allows an exact finalized repeat as a no-op. An interrupted `capture.*`
`needsAttention` shell can install the recovered captured snapshot directly;
an already-ready meeting can validate exact evidence but cannot be downgraded
or mutated. Publication-only recovery returns an aggregate with existing
transcript content and no jobs to `ready`; usable audio without transcript is
retained as `needsAttention` with `transcription.empty`. Accepting a non-empty
refined cast (`MeetingStore.applyRefinedCast`) cancels the failed
`transcription`, `diarization` and `refine` jobs it replaces, and clears a
`transcription.*`, `processing.*` or `refine.*` attention state unless another
failed job or a pending capture asset still needs it. `capture.*` errors,
failed summaries and cancelled imports stay. Any generated summary, by hand or by
a job, cancels in its own transaction every other `summary` job of the meeting
that began before that summary's run did, or was queued before it and never
claimed, and is now failed or waiting (`settleReplacedSummaryJobs`, code `processing.summary.replaced`, which does
not use up the one repair), and clears only the attention those jobs raised.
Nothing is cancelled while the meeting owes a naming pass or when a speaker
changed after that run began. A running job keeps its lease and is settled if it fails later; an
explicit retry that has not started stays.
A running job that finishes also gives way: when a summary no job wrote (its run
names no `jobID`) finished after the job was queued, `completeSummaryJob` saves
nothing and ends the job with that same code, for recordings and imports alike, and
the worker stores the discarded attempt as a cancelled run. An explicit retry or a
new request for the same summary counts as queued when it is made (`createdAt`), so
an older summary never ends it. A manual summary still being written when the job
finishes is saved later and stays on top.
For a stale content-bearing `recording` shell, ApplicationKit first performs the
repeat-safe transition to `needsAttention` with
`capture.publication.failed`, then invokes this same asset transaction in the
same launch pass. It never replaces existing transcript children. The Store
derives `ready` only when the existing content and complete validated assets
already satisfy the publication-only invariant; otherwise the shell remains
explicitly recoverable (D127).
`markMeetingNeedsAttention` is repeat-safe and accepts only incomplete live
states. The app invokes expired-lease recovery and these boundaries at process
launch, then runs the concrete D42 diarization/summary executor. Normal Stop
now reaches it through D43's atomic snapshot/initial-job handoff. The isolated
characterization fixture uses the same exact request factory and normal queue
admission without real capture evidence.
Generation runs are consumed by summary producers and accepted Refine; outbox
events and per-meeting preferences are not consumed yet. D85 explicitly keeps
Spotlight off the outbox at the measured scale.

The migration is verified both by a deterministic v5 fixture and by migrating
a scratch copy of the real release database: legacy logical rows and meeting
fields were preserved, the new workflow tables remained empty, integrity was
`ok`, and foreign-key violations remained zero. The live database was never
opened by v6 code.

The current release-upgrade gate independently treats migrations `v1`–`v5` as
the exact schema shipped in Portavoz v0.6.0. It creates a disposable file-backed
v5 library containing a bilingual transcript, cast, summary and action item,
note, Apuntador card, and relative audio reference; opening that file through
`MeetingStore` must apply `v6`–`v15` without changing any user content. The gate
requires `PRAGMA integrity_check = ok`, zero foreign-key violations, no implicit
sync seed, and the same result after a second open. A separate empty-library
case proves that a clean install creates the latest schema and also reopens
idempotently. Neither case reads or copies the user's real library.

### D4 contract (enforced, not aspirational)

- PKs = UUID string. `updatedAt` on every write, `createdAt` preserved on updates (`save()` methods fetch first).
- Persisted identity is strict: every UUID-bearing record and read model uses
  `PersistedIdentity`; malformed values throw
  `StorageError.invalidPersistedUUID` and are never replaced with a fresh UUID
  or silently omitted. Invalid persisted record enums such as segment channel
  and card/context kind throw `StorageError.invalidPersistedValue` rather than
  changing meaning.
- **Tombstones for user meetings** (`deletedAt`; future sync needs them). The
  sole D37 exception is `discardUnstartedRecording`: it can hard-delete only a
  shell still in `recording` state with no speaker, segment, summary, context
  item, or Apuntador card. `ApplicationKit.StartRecording` invokes it only
  after checking every reserved staging and published channel path. Assets
  cascade with that no-data rollback. Any file or content preserves the meeting
  for recovery.
- **Relative paths only**: `save(meeting)` REJECTS absolute paths or `..` (`StorageError.absolutePathRejected`).
- Schema-v6 `audioAsset.relativePath` independently rejects absolute and
  parent-traversal paths. Reserved assets may leave finalized media metadata
  NULL, but channel, role, path, health state, and timestamps are mandatory.
- Meeting lifecycle values, non-negative transcript revisions, bounded job
  progress/retries, unique job fingerprints, and fixed-language requirements
  are database constraints rather than caller conventions.
- Embedding preserved when the text did not change (segment save compares text).

## MeetingStore — API

Recording durability APIs are `beginRecording(_:assets:calendarEventID:)`
(atomic shell plus reservations, and the calendar event a recording was started
from when its identifier is valid), `audioAssets(for:)` (strict, live-rooted read), and
`discardUnstartedRecording(_:)` (D37-guarded no-data rollback).
`MeetingStore` implements `StartRecordingStore` by adapting same-day sequence
counting, `beginRecording`, guarded discard, and canonical
`capture.start.failed` needs-attention marking. ApplicationKit sees no GRDB
record or transaction detail; a real adapter test proves shell and all selected
assets exist before the runtime source-start callback (D49).
`calendarEventID(for:)` and `setCalendarEventID(_:for:)` read, change or, with
nil, clear a live meeting's link afterwards (D741). A change also deletes, in
the same transaction, the old event's brief sources that point to the meeting, the new event's
sources for occurrences that start after the meeting ended, and the meeting's
`suggested` names from the calendar; `applied` ones keep their Undo. Setting the
same link writes nothing. A merge whose target takes the source's link deletes
the target's suggestions the same way, and one that keeps another link leaves
the source's behind. `applyAutomaticSpeakerName` and
`replaceSpeakerNameSuggestions` take the link a calendar name was read with and
leave that name out when the stored link differs.
`declineSpeakerNameProposal(_:at:)` declines a dismissed name even when it was
offered without a stored row, and removes only the speaker's row for that name.
`installCapturedSnapshot(_:enqueue:at:)` is the D38/D43 Unit of Work for the
first durable post-capture projection and optional initial jobs; it accepts
only an untouched `recording` shell with the exact pending reservation set and
at least one published healthy, silent, or clipped channel. The snapshot is
either `captured` or `needsAttention` under one of the codes Stop preserves a
capture with (`transcription.empty`, `transcription.recovery.unavailable`,
`processing.enqueue.failed`, `capture.*`), so partial captions survive when the
finalized audio admits no recovery transcription. Recovery uses
`installRecoveredCaptureAssets(_:for:at:)`, the same captured Unit of Work for
an interrupted `capture.*` shell, and
`markMeetingNeedsAttention(_:errorCode:endedAt:at:)`; these operations protect
ready aggregates and are exact-repeat safe (D40).

Durable work APIs are `enqueueProcessingJobs(for:requests:at:)`,
`processingJobs(for:)`, `claimNextProcessingJob(kinds:owner:leaseDuration:at:)`,
`heartbeatProcessingJob`, `completeProcessingJob`,
`completeTranscriptionJob`, `completeDiarizationJob`, `completeSummaryJob`, `failProcessingJob`, and
`cancelProcessingJob`, `nextScheduledProcessingDate`, and
`recoverExpiredProcessingJobs`. `retryFailedProcessingJobs(for:at:)` is the
explicit user-recovery boundary: in one transaction it resets only exhausted
jobs to pending, clears lease/attempt/error timing, preserves job identity,
idempotency key, kind, input fingerprint, and source revision, and reconciles
the meeting to processing. Claims and scheduled wakes are capability-
filtered and owner-fenced; generated work must use its artifact completion API,
while the generic completion path remains available only to non-content jobs.
D288 gives `cancelProcessingJob(_:owner:reason:enqueue:at:)` an atomic
replacement lane and returns `ProcessingJobCancellation`. A replacement is
admitted only when no job of that kind has already been cancelled for the
meeting — the attempt being cancelled is still `running`, so an earlier
cancelled sibling means the repair already happened — and self-enqueue plus the
`(meeting, kind, fingerprint)` idempotency key keep a repeat a no-op. Nothing
about `cancelled` lifecycle reconciliation changes: a cancelled job is still
neither pending nor failed, so a meeting whose replacement is exhausted stays
`ready` and the app surfaces the missing summary instead.
`completeTranscriptionJob` validates the exact meeting/fingerprint/source
revision, replaces the live cast/transcript with one canonical meeting-owned
artifact, advances `transcriptRevision`, completes the lease, enqueues exact
diarization, and reconciles lifecycle in one transaction. Transcription and
diarization share one internal transcript-artifact envelope so identity,
ownership, tombstoning, and revision rules cannot drift between stages.
`SummaryArtifact` requires the successful generation run whose operation
fingerprint matches the job. `completeSummaryJob` validates that run and inserts
it with the immutable summary/actions, job success, and lifecycle
reconciliation inside the same lease/revision-fenced transaction. A rename
keeps the transcript revision, so an artifact also carries the names the
summary was written with (`SummaryArtifact.speakerNames`, label when unnamed)
and its run names the correction revision it read;
when the live cast shows other names, or the corrections changed, the write throws
`summarySpeakersChanged`. The workflow publishes the same draft again, or writes it
again for the voices that speak now, when its input fingerprint still holds (spec 04); otherwise `supersedeRenamedSummaryJob`
cancels the job and admits the current cast's summary in one transaction, and `requeueSummaryJob`
admits one for a live meeting. Both revive a finished job with the same
identity instead of skipping it, because a rename can return to a cast an
earlier job already saw. That bypasses the one-replacement-per-kind guard, so
both count new work in `summaryNameReadmission` and stop at
`MeetingStore.maxSummaryNameReadmissions` (3) per meeting. The transaction that
changes the meeting's corrections deletes the count, so voices corrected one line
at a time never use up the summary; only a person writes corrections. Past the cap the renamed
job is cancelled without a replacement and `requeueSummaryJob` returns nil, so
no automatic renamer keeps the summary chasing names. A job already pending or
running with the same identity is returned without counting. Storage
derives meeting lifecycle rather than asking callers to save a second,
potentially inconsistent aggregate state (D63).

`MeetingStore` conforms to ApplicationKit's post-capture storage port without
moving transaction policy out of StorageKit. The application workflow selects
supported kinds, lease/heartbeat timing, fingerprints, dependencies, retries,
cancellations, and wake timing; the adapter delegates claims and atomic
artifact publication to the APIs above. StorageKit therefore remains the sole
owner of durable rows, owner/revision fences, lifecycle reconciliation, and
aggregate integrity while exposing no GRDB record to the workflow (D104).

Canonical people use three narrow D86 APIs. `people(matchingAlias:)` applies
Core's POSIX-stable whitespace/case/diacritic/width normalization and returns
every exact live candidate in deterministic order without writing;
`people(matchingAliases:)` answers several names in one read, keyed by each
name as given (a repeated name once), and leaves out names without candidates. The
separate `createPersonAndLink` and `linkSpeaker` transactions accept only one
live, non-user observed speaker. They atomically insert/reactivate the alias,
set `speaker.personID`, and canonicalize that speaker's display name; failure
leaves no person, alias, or partial link. Creating a distinct person remains
valid when another person owns the same normalized alias. Linking an already
linked speaker to a different person, a deleted/missing person, `isMe`, or an
empty name throws `StorageError.invalidPersonLink`.

`meetingExportSnapshot(_:)` is the dedicated read-side aggregate for sharing.
One GRDB read loads the live meeting, cast, ordered transcript, newest summary
across every recipe, ordered notes, and ordered Apuntador cards. The required
meeting/cast/transcript projection remains strict; optional summary, note, and
card decoding retains the released degradable fallback. Audio bytes are not a
database concern and remain behind the application filesystem port (D52).
The format adapter removes every `speaker.personID` before encoding and again
when remapping imported speakers, so canonical device identity never travels
in a `.portavoz` bundle; accepted meeting-local display names still round-trip.

`prepareLibraryMarkdownBackupStage(mayContinue:)` is the dedicated
whole-library open-format source (D99/D181–D189). StorageKit copies the live database
into a private transient SQLite workspace through GRDB backup steps of 256
pages. The synchronous checkpoint runs between page groups; if capture closes
the gate, the partial stage is removed before returning a typed suspension.
The stage root and workspace are owner-only, the database is `0600`, and the
root is excluded from backup. A current-format workspace is named by its
stage UUID and retains an exclusive
kernel lease until close or deallocation. Creation and cleanup serialize
through a root lock; launch cleanup removes only directories whose regular,
non-symlink owner file can be locked nonblockingly and returns the exact
removed UUIDs. The app can therefore prune only matching recovery journals. A
live owner, non-UUID entry, and unknown legacy shape are preserved fail-closed.

The stage exposes a content-free keyset checkpoint containing only the exact
`startedAt` and raw record identity used by its newest-first ordering.
`adoptLibraryMarkdownBackupStage(id:cursor:)` can reopen one canonical UUID
workspace only after acquiring its abandoned owner lease under the same root
lock. It opens `source.sqlite` read-only and requires a supplied cursor to
match one exact live staged row. A live owner returns unavailable; a symlink,
unexpected file shape, invalid cursor, or unreadable database fails closed
without deleting the workspace. ApplicationKit persists this cursor only after a publication or typed
failure outcome is durable. Launch recovery catalogs operation UUIDs before
cleanup, passes them into the root-coordinated preservation set, and consumes
the exact cursor only after destination reconciliation. An adopted stage does
not remove its workspace on deinitialization; explicit `abandon()` closes the
read-only database and releases the owner lease while preserving the source for
a later attempt, whereas terminal `close()` removes it only after journal
removal.

After the copy completes, `MeetingMarkdownBackupStage.next()` selects one live
meeting root at a time in `startedAt DESC, id ASC` order and loads its strict
cast/transcript aggregate from the immutable stage. Later writes to the live
database cannot change this backup. Schema v16's matching partial index keeps
the keyset cursor logarithmic instead of rescanning previously exported roots.
A corrupt required aggregate becomes a
content-free `MeetingMarkdownBackupReadFailure` and does not block healthy
meetings. The latest live General-recipe summary preserves the released
Settings export contract; optional summary decode failure degrades to no
summary. Closing the stage removes its workspace. StorageKit returns values
only—it does not render Markdown, inspect a destination folder, or publish
files. Destination bookmark preparation and bounded resolution remain an
ApplicationKit port with a PlatformKit macOS adapter; bookmark identity never
enters the database stage or StorageKit.

The existing aggregate API remains:
`save(meeting/speakers/segments/contextItems)`, `contextItems(for:)`, `deleteContextItem(_:)` (tombstone), `save(companionCards:for:)` (preserves an existing run link and transactionally replaces optional typed evidence), `companionCards(for:)`, `deleteCompanionCard(_:)`, fixed-workflow `savePostRefineCompanionGenerationRun` / `saveReviewedCompanionGenerationRun` entry points for current-revision failed/cancelled attempts, `replaceCompanionCards(_:generated:for:)` (fixed post-Refine workflow), and `replaceReviewedCompanionCards(_:for:)` (fixed explicit-review workflow; both use current transcript/correction atomic card/run/evidence replacement with tombstones), `meetings(includeDeleted:)`, `detail(id)` (live meeting+speakers+segments), `delete(id)` (tombstone), `saveSummary(draft)` (auto-incrementing version per meeting+recipe; never touches previous snapshots; persists the D25 fingerprint and rejects user feedback), `setSummaryClaimFeedback(_:for:meetingID:)` (newest-claim-fenced replace/clear), `summary(id:recipeID:version:)` (recipe-specific snapshot, General by default), `mostRecentSummary(id)` (newest live snapshot across recipes by creation/insertion order for Meeting Detail), `latestSummary(id:recipeID:fingerprint:language:)` (D25 — with `language`, it is the exact recipe-scoped cache hit; without it, returns that recipe's translation pivot in any language), `search(text, requireAll:)` (FTS5 with snippets — hostile input sanitized), `searchSemantic(_:profile:limit:)`, `hasSemanticCorpusRows()`, `semanticIndexRequiresMaintenance(for:)`, `invalidateSemanticEmbeddings(incompatibleWith:)`, `segmentsNeedingEmbeddings`/`storeEmbeddings(_:for:profile:)`, `openActionItems`/`setActionItem(done:)`, `replaceCast(for:speakers:segments:)` (legacy/general atomic cast replacement), `applyRefinedCast(for:expectedTranscriptRevision:language:speakers:segments:generationRun:)` (validated, revision-fenced refined aggregate replacement with optional accepted-transcript provenance — D47/D65). There is no audio-retention sweep: every recording stores a `keep` policy, and the `retention` column stays for that stored value.

`detail(id)` orders summary metadata by creation time, then version, recipe,
and identity. The explicit tie-break keeps the newest immutable version first
when SQLite's millisecond date precision gives two snapshots the same
`createdAt`, including after portable replay.

Its segments — and the export aggregate's — use `ORDER BY startTime, id`, the
SQL form of `TranscriptSegmentOrder` (D288). Start time alone is not a total
order: the microphone and system channels routinely open a segment at the same
instant, and diarization slicing can land a piece on an existing start time.
Since summary and Apuntador operation fingerprints hash this projection, an
underdetermined order would let two reads of unchanged rows hash differently
and permanently supersede the derived work fenced against them. Every
`uuidString` shares the same 8-4-4-4-12 shape, so SQLite's byte-wise comparison
reproduces the Swift comparator exactly.

`spotlightDocuments()` is the D85/D329 read-side projection for local OS search.
One read transaction on the WAL `DatabasePool` (originally a `DatabaseQueue` before WAL adoption) first executes a bounded content-free overlay probe. An
accepted-only library keeps D85's fast transcript statement while still
validating D329 summary provenance; active correction history or sparse state
selects the correction-aware CTEs in the same SQLite snapshot. Both set-based
paths select every live meeting that is not excluded, its newest eligible summary across all recipes,
and its first 40 current text rows ordered by start time, rowid, and result
identity; neither performs per-meeting reads. Those rows are fetched in rank
order and joined in Swift, because SQLite does not promise that `GROUP_CONCAT`
follows a subquery's order. The correction-aware union serves
unaffected accepted rows, current-revision replacements, split parts, and merges
together; speaker-only changes retain text, suppress remains omitted, and
restore reactivates accepted text. Direct/legacy summaries serve only for an accepted reading, while a
generated corrected summary must carry the exact sparse v36 revision. Invalid
JSON, missing runs, stale lineage, or active history without current sparse
state omits the summary rather than failing the library read or publishing stale
words. Documents remain ordered by meeting start and identity,
and their summary-plus-transcript description retains the released 4,000-
character cap. Tombstoned meetings, summaries, and segments are excluded.
StorageKit returns platform-neutral `SpotlightDocument` values; Core Spotlight
batching, protection, retry, and cleanup remain private app adapter concerns.
`spotlightIndexSnapshot()` performs that meeting projection plus canonical-
person and non-dismissed confirmed/done commitment reads inside the same
read transaction (`DatabasePool.read` on file-backed stores). Its `SpotlightPersonDocument` contains only stable person
identity and preferred name; its `SpotlightCommitmentDocument` contains only
stable commitment identity, title, and optional due date. The deterministic
orders and strict persisted-identity decoding make the complete snapshot safe
to hash and retry without exposing AppIntents or Core Spotlight to StorageKit.

`SpotlightIndexingLevel` bounds that projection: `titleAndDate` publishes no
description, people or commitments; `titleAndSummary` adds the summary, people
and commitments; `summaryAndTranscript` also adds the opening transcript.
Schema v71 adds `meeting.excludeFromSystemIndex`. An excluded meeting, the
commitments it sources and the people with no live appearance in a shared
meeting are absent from the projection, and stay absent in the trash. `purge`
records those people and commitments in `systemIndexSuppression` before the
rows that link them disappear; a person becomes visible again only by appearing
in a shared meeting. Sync carries the flag when a meeting first reaches a Mac;
later changes stay on the Mac that made them.

The `automation*` reads take an `AutomationEntityAudience`. Siri, Shortcuts and
the entity catalog pass `.system(level)` and get the same limits. Ask and other
in-app pickers use `.app` and still see the whole library.

`automationMeetings`, `automationPeople`, and `automationCommitments` are the
D325 read-side catalog for native App Entity queries. Every call clamps output
to 50 rows. Exact resolution deduplicates IDs, preserves caller order, and
omits unknown or deleted truth; commitment resolution also omits dismissed
values. ApplicationKit rejects a request that mixes exact IDs with text.
Suggestion and text requests stay inside SQLite, escape `\\`, `%`, and
`_` before a literal `LIKE` match, and order meetings newest-first, people by
canonical name, and commitments newest-updated. The adapter materializes only
bounded `Meeting`, `Person`, or `Commitment` rows; it never joins or fetches
transcript segments, audio bytes, summaries, sources, evidence, aliases, or
lifecycle history. Exact Commitment Radar identity similarly takes precedence
over presentation filters while retaining the existing live/dismissed fences,
so a valid external route cannot disappear behind stale window state.

Privacy evidence adds `recordDataEgressEvent(_:)`,
`dataEgressEvents(for:)`, and `privacyReceipt(for:)`. The first is the
fail-closed `DataEgressEventRecorder` implementation used by production network
composition. Receipt reads include live generation runs but expose only their
purpose-built provider/model/time/outcome projection, never raw config,
fingerprints, metrics, or meeting content. The same read transaction also
projects `meetingSyncState.acknowledgedGeneration` and `acknowledgedEncryption`
(v76): only a positive acknowledgement records a private-iCloud copy, and only
`client-encrypted` proves that it was encrypted on a Mac. A late
acknowledgement cannot change the format of a newer one, and a remote apply
stores its own format in the same transaction. The disclosure never reverts
after later local edits or sync pause, while a pending or absent journal row
makes no cloud claim (D115, D744).

`queueMeetingSyncRewrite` raises `localGeneration` and sets `rewriteGeneration`
for acknowledged, live, unedited meetings whose copy is `unencrypted-asset`.
While both values match, a remote live envelope replaces the rewrite
(`.rewriteSuperseded`) instead of waiting behind it. A rewrite whose record is not in the current
account's zone is dropped by `withdrawMeetingSyncRewrites`, which acknowledges
the waiting generation without reusing its number. An account change calls
`forgetMeetingSyncEncryption`, which returns every row to `unknown`; the row is
filled again by a record with the same `changedAt`, whatever its generation. A
later local edit or a full-library seed clears the rewrite and stays queued.

`supportDiagnosticsSnapshot()` reads every support-safe live meeting, privacy
coverage boundary, durable job, generation run, egress event, content-free
sync acknowledgement, current audio-channel metadata, and aggregate transcript
counts inside one SQLite snapshot, then groups rows in memory to avoid one
query per meeting. Audio SQL selects only channel/role/codec, health, positive
finite sample rate, nonnegative duration/size, and finite signal values;
transcript SQL selects only per-channel and
attribution counts. The projection does not fetch audio paths or checksums,
title, language, speaker identity, transcript, summary/action/card text, or
filesystem paths.
Before the projection crosses the Store, stable database identities and stored
fingerprints are one-way hashed, labels/codes/hosts are sanitized, and raw
prompt/config/metrics/error payloads are omitted. ApplicationKit applies the
same allowlist again while encoding support format 3 and scopes an otherwise
all-local status to `all-tracked-processing-stayed-on-device` whenever the
separate sync disclosure records an acknowledged copy (D76/D115/D123).

Support format 3 adds a separately sampled, content-free host environment
(D520); it does not change this SQLite snapshot, schema or storage authority.
Process and model-residency measurements are transient and never written into a
meeting. Missing host fields in older support reports remain absent on decode.
Field collection preserves both report formats; its closed host validation and
the reliability evaluator's metadata admission evolve with the producer. Neither
consumer drops the host object to pretend a new report is the legacy format.

External audio uses the dedicated
`saveImportedMeeting(_:speakers:segments:)` Unit of Work. It validates the
meeting's relative audio path, requires every speaker and segment to belong to
that meeting, and rejects segment references outside the supplied cast with
`StorageError.invalidImportedMeeting`. One GRDB transaction inserts the
meeting root, speakers, and segments; a duplicate or injected child failure
rolls back the complete aggregate, so the Library never observes a meeting
without its required transcript (D46). The summary is later, separate
durable work, so the imported aggregate cannot roll back with it (D64).

`rewriteCurrentSummary(meetingID:_:)` reads the newest live snapshot, applies
a deterministic rewrite and inserts the result as that recipe's next version
in one write (D609). The new row links the original snapshot's generation run,
so its correction freshness is unchanged, and carries claim feedback over. A
deleted meeting, no summary or a rewrite that returns nil writes nothing.

Meeting-bundle import uses the superset
`saveImportedMeetingBundle(_:at:)` Unit of Work (D51). Before writing it
validates the relative audio directory; unique speaker/segment/note/card/action
identities; meeting ownership; cast references; segment, note and card times
below 1e9 seconds, because clock labels convert them to `Int`; summary/action
ownership; and current, card-targeted Apuntador evidence over imported segments.
A remote sync aggregate passes the same time check before it is applied.
One transaction rejects an existing meeting ID and inserts the meeting, cast,
transcript, optional summary as immutable version 1 with its action items,
notes, Apuntador cards, and their evidence. A failure in the final evidence
link insert rolls back every earlier row, while invalid foreign children are
rejected before any write.

Accepted refine drafts use the dedicated
`applyRefinedCast(for:expectedTranscriptRevision:language:speakers:segments:generationRun:)`
Unit of Work. Before writing, it requires a nonnegative source revision, a
nonempty transcript whose every row contains a letter or digit, unique children
owned by the meeting, speaker references inside the proposed cast, and no
attempt to move an existing speaker/segment
from another meeting. Inside one GRDB transaction it reloads the live meeting,
rejects a stale revision with `StorageError.staleRefineDraft`, tombstones the
old live cast/transcript, optionally inserts one validated successful
transcript run, inserts the accepted children with that run link, replaces
language including `nil`, increments `transcriptRevision`, and updates the aggregate
timestamp. Before the tombstone, the same transaction carries names from the
live cast and its corrected reading to unnamed draft voices and moves the
applied proposal of a carried automatic name to the new voice (D701). It writes
the `speakerNamingPending` marker for the new revision, and inserts a carried
name without its person link when that person was deleted while the draft was
under review (D698). Immutable summaries
are untouched. Validation, a stale draft, or
an injected child failure leaves language, cast, transcript, revision,
generation history, and summary history unchanged. A linked run must match the
meeting, transcript kind, success outcome, output language, Refine workflow,
and exact source revision. App and CLI enter this Unit of Work through the same
ApplicationKit draft/apply boundary; terminal code does not call the Store
directly (D47/D103).

`storedSpeakerNames(for:recentLimit:)` reads, in one transaction, a live
meeting's start, the distinct names its tombstoned non-user speakers carried
(newest first), live people's preferred names, and up to `recentLimit` distinct
names of live non-user speakers in other live meetings, ordered by their latest
meeting. It returns nil for a missing meeting and writes nothing (D699).

All cross-library projections are live-rooted. `libraryFacts`, `findingInputs`,
`openActionItems`, `summary`/`latestSummary`, `voiceColumns`, and `voiceBalance`
join or validate a non-deleted meeting before exposing data. Deleting a meeting
therefore removes it from Insights and library totals without mutating its
children; restoring the root returns the exact previous projections.

Library now has four independent GRDB `ValueObservation` streams (D54).
Meeting rows plus voice strips explicitly observe `meeting`, `speaker`, the
scoped `segment` columns and `meetingVoiceColumns` (D649); open items observe `meeting`, `summary`, and `actionItem`; trash
observes `meeting`; active FTS observes the base `meeting` and `segment` tables
rather than FTS5 shadow tables.

The two `segment` regions are scoped to the columns their queries read, not to
the whole table (D305). The semantic backfill writes `embedding` and
`embeddingFingerprint` on `segment` in batches, and a whole-table region made
every batch commit re-fetch the entire library, recompute every voice mix, and
re-run any active full-text query — the more of the library was being indexed,
the more often it happened. `librarySegmentRegion` covers `meetingID`,
`speakerID`, `deletedAt`, `startTime`, `endTime`, `isFinal`; `searchSegmentRegion` covers
`id`, `meetingID`, `text`, `startTime`, `deletedAt`. An embedding write
intersects neither; anything either projection shows still does, including an
insert or delete. An architecture ratchet refuses a whole-table `segment`
region in that file. Each source uses newest-value buffering and
pulls directly from GRDB's async iterator. The shared adapter adds no forwarding
task or continuation teardown cycle: its consumer owns the only upstream
iterator, so ending that consumer releases GRDB's cancellable. GRDB's
`didCancel` event closes notifications before asynchronously removing its
transaction observer; it is not a barrier for releasing all captured payloads.
Lifetime tests independently await actual payload deinitialization. A short lock
serializes iterator ownership without crossing an `await`; invalid concurrent
iteration fails with a typed error instead of racing or trapping. The three
persistent sidebar sources fail independently, so corrupt meeting projection
data does not prevent open-item or trash reads from remaining available.
Meeting rows retain the released partial fallback: if the meeting list is valid
but voice strips cannot be decoded, rows publish without strips and one inline
failure.

The existing one-shot `meetings`, `voiceColumns`, `openActionItems`,
`deletedMeetings`, and `search` APIs share private query helpers with the
observed paths; ordering, live-root joins, tombstone scope, and limits therefore
have one implementation. StorageKit keeps GRDB-specific projection types at
its edge, while the app maps them to ApplicationKit Library read contracts.

GRDB observes only commits made through its own writer, so commits from another
process need a signal (`MeetingStore+CrossProcessSync.swift`). A `portavoz-cli`
command that opens the default library for writing posts the content-free Darwin
notification `user.uid.<uid>.app.portavoz.store.didChange` after each commit;
read-only commands and other `--db` files post nothing.
`ExternalDatabaseChangeMonitor` in the app coalesces those notifications over
150 ms, re-evaluates every observation once and calls
`requestSearchReconciliation()`. When the app becomes active it also compares
`PRAGMA data_version` on the writer connection, which catches writers that post
nothing. The refresh commits a deferred transaction without taking the SQLite
write lock. Temporary UI-test stores are not monitored.

Insights has four additional independent observations (D58). Meeting chronology
observes `meeting`; confirmed participant and commitment facts observe
`meeting`, `speaker`, `summary`, and `actionItem`; voice balance observes
`meeting`, `speaker`, and `segment`; finding evidence observes `meeting`,
`segment`, `summary`, and `actionItem`. Finding keys are selected from the 60
newest live meetings inside the active `DateInterval` before transcript,
newest-summary, and action-item evidence is assembled. The newest summary is
picked by the same rule as Meeting Detail (newest creation, then insertion,
across recipes), not by the highest version. Voice balance counts each
(meeting, speaker name) once and breaks talk-time ties by name. A scope change creates a
new observation. Facts, voice balance, and finding inputs share their fetch
helpers with the existing one-shot APIs, so live-root scope, ordering, and
degradable optional-row behavior cannot drift. The app maps these projections
to ApplicationKit contracts; no GRDB projection reaches `InsightsView`.

Meeting Detail has five independent observations (D59/D75/D76). Its live root, cast,
and ordered transcript observe `meeting`, `speaker`, and `segment`; its newest
immutable summary across recipes plus current action items and typed overview/
decision evidence observe `meeting`, `summary`, `actionItem`, `summaryClaim`,
`summaryClaimSegment`, `summaryClaimFeedback`, `summaryDecisionEvidence`,
`summaryDecisionEvidenceSegment`, `summaryActionItemEvidence`, and
`summaryActionItemEvidenceSegment`; persisted Apuntador cards observe `meeting`,
`companionCard`, `companionCardEvidence`, and
`companionCardEvidenceSegment`; the privacy receipt observes `meeting`, `generationRun`,
`dataEgressEvent`, and `privacyReceiptCoverage`; durable processing observes
only `meeting` and `processingJob`. Every projection is filtered to one live meeting. The core and
Apuntador helpers are shared with `detail` and `companionCards(for:)`, while
the summary stream reuses `mostRecentSummarySnapshot`; one-shot and observed
selection, ordering, tombstone scope, and strict decoding therefore remain
identical. The app maps these StorageKit edge values into storage-independent
ApplicationKit review updates.

## Search query history (v72)

Schema v72 adds `searchQueryHistoryPolicy` (singleton `id = 1`, `isEnabled`, and monotonic `generation`) and `searchQueryHistory` (`id`, `scope`, `query`, `normalizedQuery`, `lastSearchedAt`, `sequence >= 1`, `UNIQUE(scope, normalizedQuery)`), indexed on `(scope, sequence DESC)`. Writes check `isEnabled` and optional `expectedGeneration` inside the SQLite write transaction so toggles or clearing atomically reject queued writes. Upserts refresh `query`, `lastSearchedAt`, and `sequence`, then prune entries beyond the configured cap; order and pruning follow `sequence` alone, so a clock moved back never misorders or prunes the newest write. Turning persistence off with saved rows offers a choice between **Turn off and clear** (an atomic write that disables persistence, deletes all saved rows, and advances `generation` in one transaction) and **Turn off and keep** (keeping saved rows hidden from suggestions and recall until cleared or re-enabled). Rows carry no meeting identity, so permanently purging a meeting leaves any saved query that quotes its title or content until it is cleared or ages out of the cap; an aged-out query is gone from the app, but its text can stay readable on disk (see below). Neither table joins sync aggregates, exports, Markdown backups, Spotlight projections, or support diagnostics; whole-database copies — pre-migration backups (`pre-migration/`), the Markdown backup stage (a 0600 temporary file), and the user-requested launch recovery copy — as well as Time Machine backups still copy the entire SQLite file.

Writable SQLite connections enable `PRAGMA secure_delete = ON` so deleted cells and freed B-tree pages are overwritten with zeroes going forward (clears performed before this setting took effect are not retroactively scrubbed without a `VACUUM`). It does not cover stale cell copies that page balancing can leave in the unused part of a page that still holds other rows. Clearing, removing one query, and disable-and-clear therefore empty `searchQueryHistory` and reinsert the kept rows in one transaction, which zeroes those pages. The cap prune in `recordSearchQuery` does neither that rewrite nor the checkpoint below: it is a plain partial `DELETE`, so an aged-out query can stay readable in the main file or `-wal` until SQLite reuses that space or one of those three erasures rewrites the table and truncates the log. Meeting purges and legacy retention deletes are partial deletes in shared tables, so a fragment of the deleted text can remain in the main file until SQLite reuses that space or the file is vacuumed. Permanent-erasure paths (`clearSearchQueryHistory`, `removeSearchQuery`, atomic disable-and-clear, `purge(_:)`, and legacy retention erasure) also run a truncating WAL checkpoint (`SQLITE_CHECKPOINT_TRUNCATE` on the writer connection, waiting at most 250 ms and never holding up pool reads) whenever rows are deleted. If a longer read, in the app or in another process, holds `-wal`, erasure still succeeds and the checkpoint stays pending: each blocked erasure retries once after five seconds, app activation retries while it is pending, and every launch runs one. After a meeting `purge(_:)`, FTS5 shadow tables (`segmentSearch`, `segmentCorrectedSearch`, `transcriptStructuralSearch`, `contextItemSearch`) append tombstones on trigger delete and retain tokens until FTS5 merges.

File-backed production stores now run on a WAL-mode `DatabasePool` (concurrent readers, 5-second `busyTimeout`, mode `0600` sidecar files), superseding the original Band 3–4 single `DatabaseQueue` layout. Ephemeral test and preview stores (`MeetingStore.inMemory()`) clone a single lazily migrated v72 in-memory template via SQLite's online backup API (`sqlite3_backup`), refreshing `privacyReceiptCoverage.trackingStartedAt` per clone. The original scoped-observation slices
added no migration; 3H adds only the schema-v7 receipt tables, while 3I adds no
schema and leaves all existing rows and query behavior unchanged.

Launch and presentation receipts use bounded aggregate projections (D101).
`liveMeetingCount()` counts only non-tombstoned roots without materializing the
library. `meetingBriefSummaryMarkdowns(for:)` deduplicates a bounded ID set and
returns the newest live General-recipe Markdown per meeting in one database
read; tombstoned roots, deleted summaries, other recipes, and superseded
versions are excluded. The app maps both projections to content-independent
ApplicationKit contracts, and brief commitments continue to use the existing
latest-summary-only `openActionItems(limit:)` query.

## `.portavoz` bundle (M15 L0)

`MeetingBundle` writes `formatVersion = 1` JSON without audio and a `formatVersion = 2` archive with it (spec 07); both evolve only with optional/additive fields. It exports the transcript, cast, latest summary, typed overview/decision/action-item evidence and current overview feedback, notes, Apuntador cards with optional role-separated evidence, and, if the user requests it, audio. Import remaps meeting, speaker, segment, claim, decision, action-item, action-evidence, note, card, and card-evidence IDs so that two imports are independent; evidence follows fresh segments and its typed task/card identity, feedback follows its fresh overview claim, foreign source revisions are cleared, and Storage stamps the imported meeting revision. Malformed Apuntador evidence is dropped without legitimizing a foreign card target or losing the card. An older v1 bundle without claims, decisions, action evidence, feedback, Apuntador evidence, `companionCards`, or v6 meeting lifecycle fields still decodes; absent lifecycle data means `ready` at revision zero. Local paths and canonical person IDs never travel. The imported remapped aggregate crosses ApplicationKit only after attachment metadata is reduced to unique canonical system/microphone channels with the closed extensions in `MeetingAudioLayout.channelExtensions`; StorageKit then publishes all relational content together (D51/D87/D88/D89/D90/D91). Export crosses the symmetric ApplicationKit boundary from one `meetingExportSnapshot`, clears the local directory before encoding, and preserves the newest summary across recipes with its evidence/feedback/notes/cards from the same database moment (D52).

Existing m4a/caf/wav bundles retain their format-v1 compatibility. Older app
versions whose attachment allowlist accepts only those three extensions can
reject a bundle carrying newly preserved mp3/aac/aiff/aif/m4b attachments;
format-v1 framing alone does not establish decoder or reader compatibility.

## Recordings folder — `RecordingsLocation`

- User-selectable root; persists as a plain absolute path in `recordings-root.txt` NEXT TO THE DB (file, not UserDefaults → the CLI honors the same folder). No security-scoped bookmark: the app has hardened runtime but is NOT sandboxed; TCC prompts once for protected folders (usage strings in Info.plist, including external drives).
- `currentRoot()` falls back to the default if the marker points to a missing folder (disconnected drive). `resolve(relative)` tries the current root → default (an interrupted migration remains fully readable). Under `-use-temp-store` without `PORTAVOZ_AUDIO_ROOT`, `AppStorageIsolationPolicy` derives a per-store temporary `RecordingsLocation` next to the disposable database so temporary launches never scan or mutate `~/Library/Application Support/Portavoz`.
- `migrateAudio(from:to:progress:)` moves one meeting directory at a time. A same-name destination is adopted only after recursively comparing every directory entry (including hidden children) and every regular file's bytes. Symlinks, different entry types, missing/extra children and different bytes are refused without deleting either copy. Verified duplicates retain their source through success and failure; rollback never moves a pre-existing destination back over the source.
- `migrateRoot(to:skipping:progress:)` owns movement and marker publication together. When a configured custom root is unavailable on disk, every `migrateRoot`, including the reset to the default folder, fails closed with `RecordingsMigrationError.customRootUnavailable` without rewriting `recordings-root.txt`. `forgetUnavailableRoot()` is the confirmed way out: it only clears the marker, never moves audio, and does nothing when the folder is reachable again. Settings re-reads the location when *Use default folder* is pressed and on volume mount, unmount and app activation. Once the root is forgotten nothing marks it as disconnected, so day-based retention treats expired audio left there as already removed and clears its reference; the dialog says so when automatic deletion is on. A failed marker write or reset restores directories moved in this run, including custom-root-to-custom-root and custom-root-to-default moves. Marker reset propagates filesystem failures and refuses non-regular marker entries instead of recursively deleting them. An empty chosen root is created before its marker becomes authoritative.
- A failed migration restores only its own moved directories and cleans only its own unique hidden `.partial-<name>-<UUID>` staging entry. Movement always uses an owned staged copy and same-directory publication before source removal, so a partial source-removal failure includes that entry in rollback. This requires temporary disk headroom and extra I/O even for same-volume moves. Restoration copies through a source-volume stage and preserves any recreated or partially removed origin under a unique hidden `.superseded-<name>-<UUID>` recovery name; these recovery copies are not automatically deleted. Destination cleanup is best-effort after complete original-path publication; if undo also fails, `RecordingsMigrationError.stranded` carries a count and folder without meeting names. The app translates this to `ManageRecordingStorageError.recordingsStranded`, avoiding a false generic recovery claim.
- Canonically equal roots, including symlink aliases, do not move audio. `skipping` leaves reserved live directories untouched in audio-only moves. Root changes refuse a live reservation (`RecordingsMigrationError.recordingsInUse`, which the app adapter translates to `ManageRecordingStorageError.recordingInProgress`) so a custom-root writer remains reachable. The ApplicationKit activity gate remains required before root migration; the adapter samples the live reservation again before file work.

The macOS Settings surface enters `ApplicationKit.ManageRecordingStorage` to
inspect or change the root. SwiftUI retains the native folder panel and
localized progress only. The app adapter calls the StorageKit-owned
`migrateRoot` operation and drains ordered progress before returning its result.
It does not publish the marker in a separate post-migration step. Native
regressions cover collisions, rollback, marker failures, reset, empty roots,
verified duplicates and cross-volume rollback when a scratch volume is available.
Abrupt process termination and physical-device failure remain separate from
caught-error compensation and require field qualification.

## Audio layout — `MeetingAudioLayout`

`channelFile(named:in:)` locates audio by channel inside `Audio/<uuid>/`: prefers `.m4a` after user-requested compression, then `.caf` (current capture, crash-safe), then `.wav` (pre-Jul-2026 meetings), followed by the preserved external formats `.mp3`, `.aac`, `.aiff`, `.aif` and `.m4b`. The closed `channelExtensions` catalog also validates both meeting-bundle attachment directions, so these imports keep their original audio through export/reimport. Staging names such as `system.partial.caf` or `system.partial.mp3` remain invisible. All readers (playback, Refine, clips, voice memory, bundles and CLI) pass through this layout.

Local meeting data is owner-only (best effort, `0o700` folders, `0o600` files): `MeetingStore` creates its parent folder `0o700`, tightens it when it already exists only for the default Application Support store (a caller-chosen `--db` folder keeps its mode), and restricts `.sqlite`, `-wal`, `-shm`, and `-journal` files on every open; `RecordingSession` creates or tightens the per-recording folder and `CaptureFileWriter` restricts new `.caf` outputs; compressed `.m4a`, trimmed tails, external-audio imports, `.portavoz` bundle imports, and a moved recordings root follow the same modes; `PostMeetingShortcut` creates temporary Markdown handoff files `0o600` and removes them even when process launch fails. Exported clips go where the user chooses and keep default permissions.

## Secrets — Core port and PlatformKit adapter

`PortavozCore` defines stable `SecretIdentifier` values and the Sendable
`SecretStoring` port. `PlatformKit.KeychainSecretStore` implements it with
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`; app and CLI composition create
the adapter and inject it into application credential workflows and encrypted
voice stores. GitHub, Linear, BYOK, voiceprint, and voice-gallery secrets never
enter SQLite, UserDefaults, sync payloads, bundles, or diagnostics.

On macOS, `KeychainSecretStore` uses the Data Protection Keychain (DPK, D743)
when the process holds a non-empty `com.apple.application-identifier`
entitlement, which also provides the default access group. macOS refuses to
launch a binary that claims it without an authorizing profile, so no separate
bundle check is needed. `portavoz-cli` is a symlink to the app executable (D582)
and shares that group. Dev, ad-hoc, and `swift test` builds keep the login
keychain and do not set `kSecUseDataProtectionKeychain`.

In DPK mode every `SecItem*` query names its keychain with
`kSecUseDataProtectionKeychain`. Each item carries a content-free stamp in
`kSecAttrGeneric`: a revision, a deletion flag, and the date of the login copy
it replaced.

| Data Protection item | Login copy | Read returns | Login copy afterwards |
|---|---|---|---|
| live or deleted | absent | the value, or `nil` if deleted | — |
| live or deleted | older, or the recorded replaced date | same | removed |
| live | equal or missing date | the Data Protection value | kept |
| any | newer | the login value, after migrating it | removed once verified |
| absent | present | the login value, after migrating it | removed once verified |
| absent | absent | `nil` after one more check | — |
| live | refuses access | the Data Protection value | kept |
| absent or deleted | refuses access | throws | kept |
| refuses access | present | the login value, unchanged | kept |
| refuses access | absent or refused | throws the first refusal | kept |

- **Dates** are compared from attributes alone, so an older or absent login copy
  never raises an access prompt.
- **Migration** adds when nothing is stored, otherwise replaces only the revision
  it read, then reads back value and stamp, checks that the login date is
  unchanged, and deletes. Losing a race repeats the read, at most four times,
  then throws `contended`. Any other failure returns the login value and keeps it.
- **Save** is one unconditional atomic update, or an add with one bounded retry,
  then the same verified cleanup. Saves and migrations set the accessibility class.
- **Delete** writes the deleted stamp over the secret first; if that fails it
  throws and nothing changed. A refused login delete is logged by status only and
  retried by the next read.

Without DPK a save changes only the value, and one missing-item add may retry
once. Malformed stored data fails closed with a content-free error and no
mutation. `KeychainDataProtectionTests` covers every row, both races and a crash
after each Keychain call on an injected fake; the host Keychain is never used.
The provisioned round trip remains a pre-release gate in `docs/RELEASING.md`.

Portavoz Dev keeps `voiceprint.enc` and `voice-gallery.enc` in
`Application Support/Portavoz Dev` with its own two key identifiers
(`VoiceIdentityLocation`). Every other build uses `Application Support/Portavoz`.

## Known limits

1. No SQLCipher (optional and planned, PRODUCT/security).
2. Manual/post-refine regeneration, durable post-capture generation,
   external-audio import summaries, accepted Refine transcripts, and generated
   live/post-Refine Apuntador cards now write
   validated terminal `generationRun` records. Manual success commits run, immutable
   summary, and actions together; durable success additionally shares the job's
   lease/revision-fenced completion and lifecycle transaction. An import summary
   is one of those durable jobs, enqueued by its transcript transaction. Exact cache
   hits and pre-attempt durable exits create no run;
   accepted Refine success additionally shares the source-revision-fenced cast
   and transcript transaction and links every replacement segment. Discarded,
   empty, stale, invalid, and rolled-back drafts leave no orphaned success;
   post-attempt failures and cancellations persist separately on a best-effort
   basis. The Store exposes typed run history and summary-link lookup, rejects
   orphaned success and malformed or mismatched links, and stores no meeting
   content in config/metrics. Apuntador config may additionally store only the
   `local-device`/`remote` destination scope produced by D67's egress policy;
   it stores no URL or request body. Inline diarization has no separate durable artifact
   link beyond the transcript it attributes; transient suggestions/briefs remain
   intentionally ephemeral (D62–D67).
3. `visibility` reserved and unused (sharing D12).
4. FTS at 1,000 meetings / 80k segments is measured at p50 22.8 ms and
   p95 23.9 ms (`portavoz-cli bench-fts`, spec 08). Larger-library and
   semantic-search budgets are planned in the refactor program.
## Trash (Jul 2026)

Deletes were ALWAYS tombstones (D4); the trash provides a way back.
`deletedMeetings()` returns tombstoned meetings most recent first.
`restore(_:)` clears only the aggregate root's tombstone; child rows are not
tombstoned, so meeting-scoped detail/search data returns immediately.
`purge(_:)` hard-deletes every row and REFUSES live meetings; FTS cleans itself
through GRDB's `synchronize` triggers, while the caller deletes on-disk audio.
`PurgeMeeting` then releases the audio acquisition lock and deletes the pre-migration backups, for a manual purge and for
the 30-day expiry alike; it leaves them alone when the audio or the row could not
be removed, and reports why when a backup that may hold the meeting remains.
The app exposes a collapsed "Recently deleted" section, one-click restore,
"Delete permanently", and >30-day launch auto-purge. The delete → restore,
purge, and cross-library projection-conservation paths are covered by storage
and voice-mix tests plus E2E verification. Since Band 0 slice 0A, trash cannot
affect live summaries, findings, participants, actions, voice mixes, or talk
balance; restoring a meeting exposes its untouched children again. Since Band
2 slice 2B, app delete and restore mutations enter through ApplicationKit's
`DeleteMeeting`/`RestoreMeeting` and narrow `MeetingLifecycleStore` port;
MeetingStore remains the production adapter and its storage semantics are
unchanged. Slice 2C routes manual and expired purge through a separate
`MeetingPurgeStore` projection. ApplicationKit receives pure candidates rather
than StorageKit records, preserves the strict `deletedAt < cutoff` comparison,
and continues to later tombstones when one purge fails. Slice 2D adds the
narrow `SummaryRegenerationStore`: MeetingStore adapts note reads, D25
fingerprint lookups, and immutable snapshot saves without exposing GRDB records
to the use case. Read/save failures retain the released best-effort behavior,
but persistence success is explicit in the application result.
Slice 2E keeps cache/pivot reads recipe-scoped and adds
`mostRecentSummary`: the active Meeting Detail snapshot is ordered by
`createdAt DESC, rowid DESC` across recipes. The rowid tie-breaker makes
same-timestamp insertions deterministic; recipe-specific versions and every
older immutable row remain unchanged (D45).
Slice 2F adds `saveImportedMeeting` as the production implementation of
ApplicationKit's imported-aggregate store port. The app treats the copied
audio directory as staged until this transaction succeeds and removes it
best-effort after any earlier required failure. Database and filesystem are
not one distributed transaction; the explicit staged ownership and
compensating delete form the bounded local Saga without changing the schema or
turning import into a durable background job (D46).
Slice 2G adds `applyRefinedCast` as the production implementation of
ApplicationKit's refine store port. Successful draft generation performs no
durable write; after D65, a begun failed/cancelled attempt may persist one
standalone diagnostic run. Acceptance uses optimistic revision fencing and one
aggregate/provenance transaction.
Apuntador cards are a separate optional post-commit replacement, and summaries
remain immutable history. After D66, a complete refresh atomically replaces
cards plus successful runs only when the run's post-refine source revision is
still current. An incomplete refresh preserves the prior snapshot and may store
current failed/cancelled attempts best effort. Later generic card saves retain
the established link. A source rule prevents the macOS app from bypassing the
use case through direct refine mutations (D47/D65/D66).

### Canonical live-input acceptance

`PersistRecordingInput` enters the narrow `RecordingInputStore` port. Its
StorageKit transaction accepts only a live, unfinished, nondeleted recording;
item offsets must be finite/nonnegative and content nonblank. Batches reject
duplicate IDs, add/remove overlap, foreign ownership, kind changes and reuse of
a tombstoned identity. Updating an objective retains its original UUID and
creation time; removal writes the existing tombstone. The caller acknowledges
only after commit and does not relabel a committed write as cancellation.

`installCapturedSnapshot` still rejects preexisting transcript, speakers,
summary and Companion children, but accepted context is explicitly allowed.
Snapshot context IDs must be unique. Missing rows are inserted; an existing
row's latest edit or tombstone wins over stale in-memory content. An identity
collision from another meeting or kind rejects the transaction. This applies
equally to normal Stop, its degradation ladder and empty-context recovery.
The first processing job still commits atomically with the captured aggregate.

Stop and launch recovery consult durable context, including tombstones, before
hard-discarding a no-audio shell. Accepted unspoken input remains discoverable
in a needs-attention meeting even when every capture file is absent. This uses
the existing context table, FTS and journal triggers; no migration or parallel
live-input journal is introduced. Populated reopen, transactional rejection,
stale-snapshot removal, no-audio Stop and repeat recovery tests exercise the
actual application/storage boundary.

Slice 2H makes `MeetingStore` conform to the narrow `StopRecordingStore` port.
The adapter exposes guarded empty-shell discard, canonical recovery marking,
and the existing captured snapshot plus initial-job Unit of Work; it does not
expose GRDB records or transaction mechanics to ApplicationKit. A failed first
admission rolls back before `StopRecording` attempts an explicit no-job
`needsAttention` snapshot. A real in-memory adapter test proves the successful
snapshot and exact diarization job become visible together, while the source
ratchet prevents `RecordingController` from returning to direct Stop writes
(D48).

Slice 2I makes `MeetingStore` conform to the narrow `StartRecordingStore` port.
The use case supplies one immutable meeting plus all selected pending assets to
the existing atomic reservation API before asking the capture runtime to start.
If that runtime fails, the store adapter can either perform D37's guarded empty
shell discard or mark the incomplete aggregate `needsAttention`; filesystem
evidence checks remain in a separate app-owned adapter. The architecture rule
requires `RecordingController` to enter through `StartRecording` and rejects a
return to direct reservation or concrete source/session construction (D49).

Slice 2J makes `MeetingStore` conform to
`RecoverInterruptedMeetingsStore`. Its adapter filters ready aggregates before
the pass, recovers expired leases at the workflow timestamp, projects only
meeting/transcript/job state required by reconciliation, and delegates every
write to the existing guarded discard, captured-snapshot, recovered-assets, or
canonical needs-attention transaction. ApplicationKit receives no GRDB record
or SQL detail. A real in-memory adapter test proves a ready aggregate remains
untouched while an empty interrupted recording shell is the only hard-deleted
candidate (D50).

Slice 2K makes `MeetingStore` conform to `ImportMeetingBundleStore` through
the complete imported-bundle Unit of Work. ApplicationKit supplies one
validated snapshot and one sampled timestamp; StorageKit validates every
aggregate relation before entering a single GRDB write. Summary/action rows,
notes, and Apuntador cards can no longer commit independently of their meeting,
cast, and transcript. Focused real-Store tests prove full conservation,
pre-write rejection of foreign children, and rollback when an injected trigger
rejects the final Apuntador card (D51).

Slice 2L makes `MeetingStore` conform to `ExportMeetingBundleStore` through
`meetingExportSnapshot(_:)`. One live-rooted GRDB read supplies the meeting,
cast, ordered transcript, newest summary across recipe histories, notes, and
Apuntador cards to ApplicationKit. Audio stays outside SQLite, and no database
record or SQL detail crosses the port. Focused real-Store tests prove complete
content conservation, newest-recipe selection, tombstone exclusion, and the
released optional-row degradation policy (D52).

## Measured scale baseline (Band 4A, Jul 2026)

`portavoz-cli bench-scale` creates only throwaway databases and exercises the
production schema, FTS triggers, aggregate saves, scoped detail core read, and
current pure chapter/health policies in a Release build. The tracked host
result is `docs/evidence/scale-baseline-20260716.json` (20 storage/query samples
and three expensive algorithm samples per point):

| Corpus | Exact FTS p95 | Broad OR p95 | Allocated DB |
|---:|---:|---:|---:|
| 1,000 segments / 5 meetings | 0.59 ms | 1.12 ms | 0.77 MB |
| 10,000 / 50 | 3.08 ms | 8.60 ms | 5.40 MB |
| 50,000 / 250 | 15.77 ms | 57.64 ms | 26.40 MB |
| 100,000 / 500 | 44.35 ms | 121.64 ms | 52.40 MB |

| One meeting | Scoped core read p95 | Chapters p95 | Meeting health p95 |
|---:|---:|---:|---:|
| 30 min / 1,250 segments | 4.32 ms | 0.24 ms | 24.25 ms |
| 2 h / 5,000 | 17.22 ms | 0.85 ms | 347.58 ms |
| 8 h / 20,000 | 67.70 ms | 3.84 ms | 5,385.76 ms |

D79 therefore retains the single `DatabaseQueue`: the scoped read has no
measured contention or latency case for `DatabasePool`. It also retains direct
chapter extraction and the existing segment embedding BLOB layout. Exact FTS
still meets its p95 50 ms budget at 100k segments; the OR question path misses
because its candidate set is broad, so query selectivity is the next search
work before a vector/storage migration. `MeetingHealth`, not SQLite or chapter
extraction, is the first detail optimization. Band 4B must preserve arbitrary
overlap semantics and rerun this exact matrix before any later architecture is
selected.

Band 4B fulfills that gate without changing storage. The tracked comparable
report is `docs/evidence/scale-baseline-20260716-after-health.json`:

| One meeting | Health before p95 | Health after p95 | Speedup |
|---:|---:|---:|---:|
| 30 min / 1,250 segments | 24.25 ms | 2.55 ms | 9.5× |
| 2 h / 5,000 | 347.58 ms | 9.94 ms | 35.0× |
| 8 h / 20,000 | 5,385.76 ms | 41.39 ms | 130.1× |

The algorithm adds only an in-memory prefix maximum-end array over the already
loaded, sorted transcript. It changes no row, index, schema, query, observation,
or persisted output. Scoped reads remain p95 16.27 ms at 5k and 64.91 ms at
20k in the after report. D80 therefore continues to reject a `DatabasePool` or
detail cache: the next measured miss is broad OR candidate selectivity, not
storage concurrency.

Band 4C changes no schema or database concurrency model. StorageKit exact FTS
orders by FTS5's hidden `rank`, which defaults to the same BM25 score and is
characterized against explicit `bm25()` IDs. Every `SearchHit` now exposes the
complete segment text for retrieval while preserving the bounded highlighted
snippet consumed by Library, CLI, and MCP search surfaces. Quoted hostile input,
AND semantics, tombstones, and observation regions are unchanged. IntegrationsKit,
not StorageKit, owns the bounded per-term RAG policy (D81).

The comparable report is
`docs/evidence/scale-baseline-20260716-after-search.json`:

| Corpus | Exact FTS p95 | Lexical Ask p95 | Previous lexical p95 |
|---:|---:|---:|---:|
| 1,000 segments | 0.47 ms | 1.89 ms | 1.14 ms |
| 10,000 | 2.37 ms | 5.80 ms | 8.03 ms |
| 50,000 | 11.93 ms | 25.12 ms | 53.59 ms |
| 100,000 | 30.99 ms | 66.89 ms | 111.19 ms |

Both published lexical targets pass. D81 therefore retained FTS5,
`DatabaseQueue`, and the current embedding BLOB layout pending Band 4D's
semantic measurement.

Band 4D measures that semantic path without changing it. The dedicated Release
harness creates a fresh production-schema process for each corpus, stores
normalized 512-dimensional Float32 BLOBs, validates the exact fixture vector
ranks first, and records wall time, Mach-timebase-corrected CPU, footprint,
payload, and database size. Results:

| Corpus | Wall p95 | CPU p95 | Incremental footprint p95 | Database |
|---:|---:|---:|---:|---:|
| 1,000 segments | 2.62 ms | 2.66 ms | 0.17 MiB | 4.36 MiB |
| 10,000 | 29.72 ms | 30.26 ms | 8.42 MiB | 42.26 MiB |
| 50,000 | 159.07 ms | 161.98 ms | 8.44 MiB | 208.38 MiB |
| 100,000 | 325.41 ms | 328.43 ms | 8.50 MiB | 416.54 MiB |

The 100k latency/CPU path misses 100 ms while footprint remains bounded. D82
therefore selects streamed, allocation-free, bounded-top-k adapter work for
Band 4E. sqlite-vec and the additive `segmentEmbedding` layout remain
conditional on the comparable after report still missing.

Band 4E implements that adapter without changing the schema or vector format.
The first query streams only SQLite-owned BLOB bytes and rowids, scores each
exact production-width vector with Accelerate, and retains deterministic
bounded top-k candidates. It excludes tombstoned meetings through a single
subquery rather than a join per vector; a second bounded query materializes
complete segment text only for winners. Wrong-width/non-finite vectors, empty
queries, and non-positive limits return no invalid hits. Comparable results:

D290 extends the exact adapter with a positional multi-query entry point. The
store normalizes all usable variants before opening its database read, streams
the corpus through one cursor owner, maintains one bounded top-k per variant,
and hydrates current winners before restoring the caller's original positions.
Wrong-dimension or non-finite variants retain an empty slot instead of shifting
cross-variant ranking inputs.

| Corpus | Wall p95 | CPU p95 | Incremental footprint p95 | Absolute peak p95 |
|---:|---:|---:|---:|---:|
| 1,000 segments | 0.51 ms | 0.55 ms | 0.03 MiB | 6.75 MiB |
| 10,000 | 9.86 ms | 9.95 ms | 8.41 MiB | 15.50 MiB |
| 50,000 | 45.18 ms | 45.86 ms | 8.44 MiB | 15.66 MiB |
| 100,000 | 90.22 ms | 91.26 ms | 8.42 MiB | 15.66 MiB |

The 100k wall/CPU path is 72.3%/72.2% faster and passes both targets. D83
retains exact schema-v7 Float32 BLOBs and rejects sqlite-vec, a new embedding
table, and approximation at the measured scale.

D318 removes the later repeated page-copy regression without changing that
storage or ranking contract. A file-backed macOS `MeetingStore` asks SQLite to
map at most the first 512 MiB of `main` only when its symlink-resolved directory
is on an internal local volume. SQLite maps file pages on demand, may clamp or
ignore the request, and falls back to ordinary reads beyond the effective cap.
Every other platform and volume keeps the default path. Three independent 20-query Release
runs at 100,000 × 512 dimensions measured wall p95 67.25/63.98/63.49 ms and CPU
p95 68.07/64.90/64.30 ms; baseline process footprint stayed 9.22–9.47 MiB and
incremental p95 stayed 0.16–0.19 MiB. File-backed semantic ranking and scores
are characterized across close/reopen, and the effective SQLite limit is
asserted on an internal macOS test volume; a separate location ratchet proves
that a database-file symlink is resolved before volume classification. The
canonical 9 Aug release ledger confirmed 63.53/64.54 ms wall/CPU p95 and
0.17 MiB incremental footprint while every other measured journey stayed
inside its budget.

The scope guard is deliberate. SQLite warns that an underlying I/O fault on a
mapped page is delivered as a process signal instead of a recoverable SQLite
error. Portavoz therefore does not map network, removable, unclassified, or
externally attached databases; its shipped library path is app-owned internal
Application Support. A future selectable library database, multi-process
writer, or non-macOS adoption must revisit D318 instead of inheriting it.
D176–D178 and D196–D200 retain `NULL` embedding rows as the durable retry
ledger while ApplicationKit coalesces redundant background-maintenance flights,
pauses between committed batches, and resumes from explicit app
lifecycle/mutation/capture-stop signals. D198 strengthens the write boundary:
`segmentsNeedingEmbeddings` returns segment/meeting/revision/text source
identity, and `storeEmbeddings(_:for:profile:)` accepts only an exact
candidate/vector set plus a valid compatibility profile. Each non-empty vector
must match the declared dimension and contain only finite values. Each
conditional update requires that same live unembedded segment, exact text, and
a live meeting at the selected transcript revision; vector and profile
fingerprint publish atomically. Concurrent
publication, correction, replacement, or deletion is an idempotent skipped
outcome and cannot overwrite current derived state. Ask and Library only read
vectors carrying the active fingerprint; their shared typed readiness probe
checks at most one missing or incompatible row and never changes storage.
Maintenance resets incompatible derived vectors and fingerprints to `NULL`
before rebuilding; exact FTS and authoritative transcript state are unchanged.
D200 wraps that cursor in an independent content-free admission and retry
ledger. Source generation plus the active profile creates one idempotent
operation identity; a lease and heartbeat prove the current scheduling owner,
not indexing progress. Capture suspension refunds the attempt. Ordinary
failures use bounded future scheduling, and an expired owner is recovered on
relaunch. The earliest pending retry or unexpired predecessor lease exposes
one deterministic wake. There is no polling loop, second progress cursor, or
second product indexing lane.

D202 deliberately changes no StorageKit schema or query. ApplicationKit's
candidate `RetrievalChunk` model retains ordered current segment identities,
source metadata, a stable membership ID, and a content-sensitive fingerprint
so turn-level retrieval policies can be benchmarked without making them
durable. Production remains one embedding per segment in schema v18. A future
chunk adapter must persist only rebuildable derived state, validate its
meeting/revision/source membership atomically against current rows, and
materialize citations from those rows rather than treating chunk text as new
authoritative evidence. Until that adapter passes the canonical quality and
resource gates, no chunk table, migration, maintenance cursor, or alternate
product search lane exists.

D203 adds only a disposable CLI benchmark projection. It may save one derived
speaker-turn candidate as one temporary segment so the existing production
retrieval implementation can rank it, but the owner-only observation maps the
candidate back to every ordered canonical fixture segment. This is not a
StorageKit schema, migration, product write path, or authorization to persist
chunk text in the user library.

D204 versions only tracked synthetic fixtures and publishes a private
content-free comparison receipt. Historical fixture verification, scorecard
comparison, and receipt publication do not create a database schema, migration,
derived corpus row, or product maintenance operation.

### Capture report (schema v50, D482)

A nullable `meeting.captureReport` blob stores the validated Codable root
value using sorted JSON keys so repeat-safe writes compare canonical bytes. Existing rows remain NULL/unknown; no migration fabricates conservation
evidence. Reports have one to three unique channel records, nonnegative
integer counts, closed failure codes, optional pinned `sampleRate`, optional
`alignmentPaddingFrames` (startup `.initialOffset` alignment excluded from
mid-stream `paddingFrames`), optional integer-frame `discontinuities` with open
forward-compatible `CaptureDiscontinuityReason` decoding (unknown future values
decode to `.unknown` and strip only the diagnostic map instead of throwing so
stored or synced meetings stay readable), optional `discontinuitiesTruncated`,
and no PCM, paths, or provider text. `requiresAttention` is computed on read and
flags mid-stream padding when any single mid-stream discontinuity exceeds
`0.5 s`, when mid-stream discontinuities longer than `100 ms` add up to more
than `2.0 s`, or (when the discontinuity map is missing/truncated)
`paddingFrames` exceeds `0.5 s` (preserving legacy `paddingFrames > 0` when
`sampleRate == nil`; D726). Core counters still fail closed on corrupt
values; `CaptureReport.hasSameEvidence(as:)` excludes optional diagnostic fields
(`addedProcessIDs`, `sampleRate`, `alignmentPaddingFrames`, `discontinuities`,
`discontinuitiesTruncated`) so older sync peers remain conflict-free.
Stop installs the report in the captured aggregate transaction; a failed
zero-file capture retains a needs-attention shell instead of being discarded.
Successful derived jobs clear only their own processing errors. Bundle and
sync root projection retain the report; replay preserves existing evidence
when a legacy peer omits it and rejects conflicting authority atomically.

### Skill identifier byte bound (schema v51, D497/D509)

`SkillDefinition.maximumIDByteCount` is a UTF-8 byte limit and the v40 offer
tables already check `length(CAST(skillID AS BLOB))`. The v35 `skillDisablement`
table still checked `length(skillID)`, which SQLite counts in characters, so a
multibyte identifier could be persisted as disabled while being invalid
everywhere else in the Skill domain. The old writer also counted characters:
rebuilding the table under a tighter CHECK prevented populated libraries from
opening. v51 now preserves every denial and timestamp in place and adds byte
constraints on INSERT and UPDATE OF skillID. Existing oversized identities stay
disabled; they are never discarded or renamed. Timestamp-only updates and
deletion do not introduce a new identity. `MeetingStore.isPersistableSkillID`
remains the shared Swift validator for writes and receipt filters.

Databases that already completed the earlier v51 table rebuild retain its byte
CHECK, which enforces the same new-write contract; no migration replays and no
version bump is needed. File-backed tests open populated v50 through
`MeetingStore`, preserve ASCII, accented, decomposed and emoji deny keys plus a
meeting, check integrity and foreign keys, reject new oversized insert/update
operations, and reopen. A separate fixture proves successful earlier v51
databases remain compatible. This does not certify private-library upgrades.

### Durable audio-import admission (schema v52, D522)

`enqueueAudioImports` atomically admits distinct selected-file identities, their
incomplete meeting rows and existing owner-leased `audio-import` jobs. It refuses
changed input under an existing identity and rolls back a batch if a later file
conflicts. A file extension outside `MeetingAudioLayout.channelExtensions`
rejects the whole batch, because playback could not locate its copy. `audioImportInput` requires the current lease; `cancelAudioImport`
retires queued or running ownership without making an incomplete import ready.
The additive input table binds job and meeting together through a composite
foreign key. Input is private and bounded to 1 MiB per file and 16 MiB per
selection, with at most 1,000 distinct files; admission rejects instead of
truncating. It includes the once-sampled
recognition/output policies, a reserved copy UUID and an opaque local source
bookmark. The incomplete meeting's `audioDirectory` is reserved at admission,
as for capture; only copied-digest/bookmark retirement certifies acquisition.
The bookmark is
the explicit D522 exception, not an absolute `audioDirectory` or portable source.
No bundle, sync, MCP or support projection includes the table; raw local database
backups do include it.

`publishAudioImportCopy` accepts only an immutable
`Audio/<meeting UUID>/Imports/<reserved copy UUID>` directory and canonical SHA-256.
The caller must finish and verify the actual file first. The transaction checks
the unchanged reserved directory on the incomplete meeting and replaces the external
bookmark with owned-copy metadata. Repeating the same publication is inert;
replacing the published copy is rejected. The original admission fingerprint
remains the job identity, while a separate digest checks the current bounded
payload. These checks detect inconsistent records; they do not authenticate a
database against an attacker who can rewrite both payload and digest.

`completeAudioImport` reuses transcript validation and publication machinery,
requires revision zero, empty prior cast/transcript, matching copy digest, live
meeting and current lease, and commits content, revision, job success and the
`summary` job the import is owed (`enqueue`) together.
It preserves intervening title edits. Silent imports may retain owned audio with
an empty transcript; existing non-import artifact validators still require text.
`retryAudioImport` resets only failed/cancelled work under explicit user intent,
retaining job identity and copied audio. It cannot steal a live lease or replay
success. Expired work uses the existing processing-job recovery policy. Because
the lease ignores tombstones, the worker re-reads the live job after each
heartbeat and suspends (refunds) an attempt whose meeting was trashed instead of
finishing model work that publication must reject.

Destructive audio compression and silent-tail trimming share one settled-audio
query, `MeetingStore.settledAudioOwner` (`canCompressMeetingAudio` and
`canTrimMeetingAudio`, through `isMeetingAudioSettled`, each read it from one
database snapshot, D729). The request must name one live canonical meeting
directory with zero `pending` or `running` processing jobs. Trim requires
lifecycle `ready` because it rewrites the transcript; compression also admits
`needsAttention` (for example after an optional summary failed), as it did
before settled admission, unless the meeting's `lastProcessingError` starts
with `capture.` or a live capture asset is still `pending`: an interrupted
capture's files belong to recovery. Import directories
additionally require matching, validated input and job identities, a published
copy and successful job completion; pending, running, failed, cancelled,
tombstoned or inconsistent imports remain protected. Missing authority inside
the reserved Imports namespace cannot become ordinary-recording permission.
Existing non-import recordings and completed imports keep compression behavior
for lossless channels (`MeetingAudioLayout.losslessChannelExtensions`: CAF, WAV,
AIFF, AIF); imported MP3, AAC and M4B are never re-encoded. Compression never
rewrites input authority or substitutes a lossy Retry source. After durable
publication (`renamex_np(..., RENAME_EXCL)`, or an `O_EXCL` placeholder plus
`rename` on volumes such as exFAT that lack it, then parent-directory `fsync`),
`recordCompressedAudioAssets` runs outside the caller's cancellation and
upserts derived `AudioAssetRole.compressed` (`role = "compressed"`,
`container = "m4a"`, `codec = "aac"`, linked via `sourceAssetID`) without
marking capture rows `supersededAt` and without bumping `meetingSyncState`;
`tombstoneMissingCompressedAudioAssets` reconciles any `.compressed` row whose
`.m4a` no longer exists on disk (an existing but unreadable file keeps its
row), and `compressedAudioDigests` gives reconciliation each live row's
SHA-256. Recording metadata identical to a live row writes nothing. Refine
trusts `.compressed` row SHA-256 digests when byte counts match.
Schema v53 adds the nonunique `meeting_on_audioDirectory` index to this exact
owner lookup. The upgrade accepts existing duplicate paths; the same two-row
admission query still rejects them. Query-plan regression uses the production
request and requires indexed search rather than a full Library scan. This is
access-path evidence, not a measured UI latency claim.
`MeetingStore.audioCompressionCandidates()` enumerates live `ready` meetings
through the same `settledAudioOwner` predicate (never `needsAttention`, unlike
manual compression) alongside their live
`.capture` `audioAsset` durations/formats and local `settledAnchorDate` so
storage footprint estimation never needs to decode lossless files on disk
(D730, D731). `InspectRecordingStorageFootprint` and
`CompressMeetingLibraryBatch` enforce the 7-day minimum safety window from
`AudioAutoCompressionSetting.after7Days.minimumAgeSeconds` over
`settledAnchorDate` by default (fail-closed when an anchor is missing, D745):
default reclaimable counts and bytes cover only eligible meetings, while recent
meetings are tracked separately and compressed only when `includeRecent: true`
is passed explicitly. On the default path, per-meeting anti-TOCTOU admission
reuses `canAutoCompressMeetingAudio(relativeAudioDirectory:olderThan:)` so a
meeting re-settled after listing or supplied explicitly while recent stays
lossless. `RecordingsLocation` exposes
`configuredCustomRoot()`, `unavailableConfiguredRoot()` (detecting an unmounted
or deleted custom folder recorded in `recordings-root.txt`), deduplicated
`activeRoots()` across the active and fallback roots, and a hardened
`removeAudioDirectory(_:in:)` helper shared by permanent purge and audio
retention that validates relative `Audio/...` segments, rejects symlinks at
every path component via `lstat`, and prunes empty intermediate parents
(`Imports/` and `<meeting>/`) strictly below `Audio/`. It attempts every root
before rethrowing the first refusal, so a rejected path in one root never
leaves the other root's copy behind. Only `ENOENT` counts as already removed;
any other `lstat` failure throws. While a configured custom root is missing,
the instance form removes from every reachable root and succeeds when one held
the directory; otherwise it refuses with `rootUnavailable`, which keeps a
permanent delete in Recently deleted when that drive is unplugged.

Global day-based audio retention (D731) uses one local settled-age clock shared
across retention candidates (`audioRetentionCandidates(olderThan:)`),
Settings confirmation counts (`countAudioRetentionCandidates(olderThan:)`),
anti-TOCTOU expiration checks (`canClearExpiredMeetingAudio`), and automatic
age-based compression:
`audioSettledAnchorDate = max(endedAt ?? startedAt, meeting.createdAt, maxSucceededJobFinishedAt)`.
Using that anchor protects old imported recordings (`sourceModifiedAt` older
than the retention window) and sync-replayed rows (`createdAt` rewritten from
another Mac) from expiring prematurely. `canClearExpiredMeetingAudio`
re-verifies settled ownership (`ready`-only, zero active jobs) under the
meeting folder lock before any file is removed. Once the files are gone,
`clearExpiredMeetingAudio` matches only the meeting and directory, so a trash or
reprocess that lands in between cannot leave rows pointing at deleted audio. It sets
`meeting.audioDirectory = NULL` without touching `meeting.retention` or any
portable sync column (leaving `meetingSyncState.localGeneration` unchanged),
and tombstones live `audioAsset` rows. Per-meeting `meeting.retention` remains
an unread/unwritten synced field in v1; voice strip rebuilds
(`buildVoiceStrips`) fall back to `endedAt - startedAt` when live `audioAsset`
rows are tombstoned after retention.

Orphan audio auditing (D735) uses `MeetingStore.referencedAudioDirectories()` to
gather every `meeting.audioDirectory` across live and trashed meetings,
`Audio/<meetingID>` for every `audioImportInput` row (decodable or not), and
every `audioAsset` parent directory.
`RecordingsLocation.auditOrphanAudioDirectories(referencedDirectories:now:graceInterval:)`
pauses immediately when a configured custom root is unavailable. A folder counts
as a leftover only when its `Audio/<name>` is a UUID that no reference uses
(nested `Audio/<meeting>/Imports/<copy>` paths protect the meeting folder), it
holds nothing but finished meeting audio (`<channel>.<known extension>`,
`Imports/<uuid>/<channel>.<extension>`, `.DS_Store`), and every entry's later of
`mtime` and `ctime` is at least 24 hours old. Other files, capture staging, and
symbolic links (checked with `lstat`) disqualify the folder, so a user's own
`Audio/` files in the chosen root are never offered. Cleanup moves only the
folders the user confirmed to the macOS Trash (`trashAudioDirectory`); without a
Trash, or when the move fails, the folder stays in place. Every active root is
tried, and `AudioTrashOutcome` reports the copies moved, their bytes, and the
copies kept. The audit knows only this Mac's library, so audio from another Mac
sharing the root, or missing from a restored library, can qualify. A cancelled
audit stops walking. The app never audits the real library root from a
disposable `-use-temp-store` database. Discarded starts, stops, and recovery
shells use `removeEmptyAudioDirectory` instead: it removes only an empty folder
and leaves any unexpected file in place.

Trimming a silent tail (D607) uses the `ready`-only `isMeetingAudioSettled`
admission through `canTrimMeetingAudio`. `trimMeetingTail` is one write fenced on the
expected transcript revision (`staleRefineDraft` on a mismatch). The same write
rechecks lifecycle `ready` and absence of pending or running jobs after
asynchronous audio staging; a changed admission fails with
`audioTrimUnavailable` before any transcript mutation. This closes work queued
during staging. Within the app process, `MeetingAudioDirectoryLock` gives trim,
compression and Refine exclusive use of the folder from resolution through the
file swap; another process is not covered. The write tombstones rows
with `startTime >= cutoff`, clips rows whose `endTime` crosses it while keeping
their identity, sets `endedAt = startedAt + cutoff`, increments
`transcriptRevision` and refreshes the correction search projection. A
non-positive or non-finite cutoff is `invalidTrimCutoff`.

The external bookmark does not outlive an import that can no longer use it.
`cancelAudioImport` retires it in the cancelling transaction when no owned copy
was published, and the worker calls `retireFailedAudioImportSource` after a
terminal failure (the store re-checks that the job is `failed` and uncopied, so a
scheduled retry keeps its source). A retired input has neither a bookmark nor a
copy (`canResume == false`); `retryAudioImport` rejects it, the queue page reports
`canRetry == false`, and the UI asks for a fresh selection instead of offering
Retry. A failure after publication keeps the owned copy and remains retryable.
Acquisition contention (`import.copy.busy`) is not terminal: the worker fails the
attempt with `retryAt` (5 s, then 10 s, … capped at 60 s) inside the job's
bounded attempts, and the queue's scheduled wake resumes it automatically.

File-backed reopen and injected child-write failures exercise these storage
boundaries. `ProcessAudioImports` now consumes them through a native copy adapter
and the existing model workflow through app-owned Library admission/supervision.
Real-file tests complement storage tests without certifying real model output. The request reserves the acquisition directory
before any file write. Under native acquisition exclusion, the worker reads its
current input, validates the original and replaces only that unpublished stage.
Rejected publication retains its durable staging identity; published input takes
the verification path instead; like `RecordingsLocation.resolve`, verification
falls back to the default recordings root for a copy published while the custom
root was unavailable. Purge uses the same reserved location, so both
unpublished staging and published audio participate in the existing trash policy.
Native copy and acquisition bridges reject cancellation in the calling task
before spawning detached work. Child-only cancellation checks are insufficient:
an already-cancelled caller could otherwise reclaim its prior unpublished stage
before the cancellation handler reaches the new task. Cancellation after launch
still forwards to and joins that task; it does not promise to undo completed I/O.
`deletedMeeting` is a single-row tombstone lookup, not aggregate hydration or a
whole-trash scan per deletion. The app purger reads it under native acquisition
exclusion shared with restoration; automatic expiry rechecks the strict cutoff
against the current row before file removal. No second cleanup authority is added.

`audioImportQueuePage` and its scoped observation join import input, job and live
meeting rows without projecting bookmarks or transcript text. Limits are 1–50
(default 20); negative offsets or invalid limits reject. Counts and the page are
read in one transaction, with unfinished work first and deterministic creation/
job-ID ordering. The presentation can page through completed imports without
hydrating whole meeting aggregates.

Recording start and Settings root migration share the MainActor-owned storage-move
admission fence. The mover sets it before its first suspension and retains it
through commit or rollback; recording start checks it before publishing
`preparing`, with no suspension between those steps. If capture wins admission
first, the existing migration activity gate rejects its preparing/recording/
processing phase. This is a process-local fence, not an interprocess file lock.

## Legacy dictation data (schemas v54 to v59, D576, D640)

The dictation migrations (v54 to v59) live in `Sources/StorageKit/Schema/Legacy` and are
frozen: their text and label limits are literals (20,000 and 256), not the app's current
constants, so the schema they create can never drift (D640). v59 also rebuilds the shared
egress journal through `admitDictationPolishEgress`, which stays in
`Schema+GlobalDataEgress.swift` and already uses only literals.
The `dictation-polish` operation, `dictation-text` classification and
`dictation-polish-mode` consent stay in PortavozCore only so those 1.x receipts decode:
`globalDataEgressEvents()` still reads and validates them, while
`recordDataEgressEvent` rejects any new dictation polish attempt before it opens a write.

`LegacyDictationRetention.swift`, next to them, is the facade for that data now that
Portavoz no longer dictates. The app's `LegacyDictationModel` is its only caller: it purges
when the app opens, after the Mac wakes and whenever capture ends, logs a failure without
showing it, and deletes on request from Settings › Data & privacy or the one-time notice that
dictation moved to Secreteo. `purgeExpiredLegacyDictationData(now:calendar:)`
removes, in one transaction, history older than the stored 7, 30 or 90 days, stats days
older than 365 local days and retry-dedupe rows older than two days, whatever the consent
rows say (today stats with counting turned off are never pruned, but nothing shows them); a second call removes
nothing, and any failure, a missing policy row included, reaches the caller and removes
nothing; a stats horizon the calendar cannot compute fails instead of falling back to
today. `legacyDictationRows()` counts what is left. `deleteAllLegacyDictationData()`
deletes every history and stats row, keeps the content-free egress receipts, and advances
the history generation (stats have none), and runs FTS5 `delete-all` on
`dictationRecordSearch` in the same transaction, so no dictated word stays in its segments. A
purge that removed history runs FTS5 `optimize` in its transaction, which merges the
segments and drops the expired words. Writable connections enable `PRAGMA secure_delete = ON`
and run a truncating WAL checkpoint after deleting rows; its limits are listed under
[Search query history](#search-query-history-v72). Whole-database copies and Time Machine
backups remain separate. Copied meeting notes stay: a deleted dictation
cascades only its note link. Everything is SQL, with no dictation type.
`LegacyDictationFixture.swift`, compiled only in debug builds, seeds one stats day so a
disposable UI-test library looks upgraded.

`MeetingStore` has no other dictation API: only the facade and that debug fixture write
these tables. What the frozen migrations left in a 1.x library:

- `dictationHistoryPolicy` (v54, v56): one row that starts off (`isEnabled = 0`,
  `keepsOriginal = 0`, 30 days, generation 0, and since v56 `exposesToAgents = 0`).
  `retentionDays` is 7, 30 or 90; the facade reads it as the history horizon.
- `dictationRecord` (v54, rebuilt by v59 to admit `polish`): one row per dictation
  session, keyed by its UUID, with the final text, the original only when it was kept,
  mode, language, engine, application name and bundle ID, and delivery. CHECK
  constraints bound text to 20,000 and labels to 256 Unicode scalars and close
  `mode`, `language` and `delivery` to their known values. No audio, window title,
  URL or surrounding text was ever stored.
- `dictationRecordSearch` (v55): an FTS5 external-content index over the final and
  kept original text (`unicode61`), kept in step by triggers. A trigger delete only
  appends a tombstone; the facade's `delete-all` and `optimize` remove the words themselves.
- `dictationStatsPolicy`, `dictationStatsDay` and `dictationStatsCounted` (v58):
  counting consent (off by default), per-day totals by application (`''` when
  unknown) and the per-dictation retry dedupe.
- `dictationMeetingNote` (v57): which meeting note was copied from which dictation.
  The copy is an ordinary `contextItem` note that follows every note path (FTS,
  meeting sync, export, Ask); the link has no sync triggers and stays on this Mac.
  Deleting the dictation cascades only the link; deleting the meeting or purging the
  note cascades the link too.

Isolation: sync aggregates, per-meeting export/import, Spotlight, MCP/CLI,
support diagnostics and settings transfer name their tables, so none reads
dictation rows. Three paths copy the whole database file and therefore include
them: pre-migration backups (`pre-migration/`), the Markdown backup stage (a 0600
temporary file excluded from backup that renders only meetings), and the launch
recovery copy the user requests when the database cannot open. Like meetings, the
main database is part of Time Machine backups; `PRAGMA secure_delete = ON` and
truncating WAL checkpoints act on the active database and `-wal`, not on external
copies or backups.

Upgrade coverage: a synthetic library at each dictation starting schema, from
v54 to the latest, opens and reopens with every dictation row, policy, link,
stats row and egress receipt intact, every FTS5 index healthy and no foreign-key
violation; deleting the dictation rows afterwards leaves the copied note in
place (`StorageUpgradeTests+LegacyDictation.swift`). `LegacyDictationRetentionTests`
seeds rows with SQL only and covers the facade, the copied-note cascade and the
consent defaults the frozen migrations seed.

A real library is checked the same way from a coherent SQLite backup
(`sqlite3 -readonly <library> ".backup <file>"`, run while the app is open if a
read-only open fails), never the live file. With
`PORTAVOZ_LIBRARY_COPY=<file>`, `StorageUpgradeTests+LibraryCopy.swift`
refuses a file with a non-empty `-wal`, restores it into a fresh folder, opens,
closes and reopens it with meetings, notes, segments, summaries, action items,
enhanced notes, translations, copied-note links and egress receipts unchanged,
integrity,
foreign keys and every FTS5 index healthy, then expires every legacy row with a
clock past all horizons and keeps every note. Without the variable the test
skips.

### Transcript translation (schema v60, D595)

v60 adds `transcriptTranslation` (primary key `meetingID` + `targetLanguage` in
`en`/`es`, `sourceTranscriptRevision`, `sourceCorrectionRevision` of `accepted`
or a 64-character digest, `createdAt`; cascades from `meeting`) and
`transcriptTranslationLine` (`rowID` of the transcript row, non-empty `text` up to
20,000 characters; cascades from its translation). Only translated rows are stored.
`requestTranscriptTranslation` enqueues the `transcript-translation` job for one
reading fingerprint without reconciling the meeting lifecycle, returns an active
job as is and resets a settled one; `cancelTranscriptTranslation` cancels pending
and running ones, so a running worker loses its lease.
`validateTranscriptTranslationLease` reads the same running-state, owner and
expiry fence used by publication before each translator call without renewing or
mutating the job, and reports a job purged with its meeting as a lost lease. Lease
loss leaves cancellation or a replacement owner's work intact.
`completeTranscriptTranslationJob` requires the owned lease, the job's kind,
meeting and fingerprint, the current `transcriptRevision`, and the current
correction revision, then replaces that language's translation and succeeds the
job in one transaction. `reconcileProcessingLifecycle` ignores translation jobs.
`observeTranscriptTranslations` feeds Meeting Detail; a tombstoned meeting exposes
none. It tracks `meeting` only for liveness, and every job transition touches
that row, so the observation drops unchanged values.

### Voice strip columns (schema v61, D648)

`VoiceColumns` (PortavozCore) folds attributed turns into equal time columns:
each column holds the voice with the most speech inside it, ties to the lower
index, or `silence` (255) when nobody covers 30% of it, at most 2 000 columns.
`VoiceColumns.strip` indexes voices in first-heard order and stretches the
duration to the last turn.
ApplicationKit adds the drawing rules: one column per 2 pt of width
(`count(forWidth:)`) and `calmed`, which lets a lone column between agreeing
neighbours take their value for small sizes.

v61 stores 200 columns per meeting in `meetingVoiceColumns` and the voice index
map in `meetingVoiceColumnsVoice`, so library rows and Today can draw without a
transcript. The turns are the readable rows of live speakers
(`MeetingStore.readableRows`, D688): final accepted segments composed by
`TranscriptRowComposition.readableRows`, the rows Meeting Detail shows. A line
without words is not a row, a merged line is one row over its sources' span,
split parts carry their own speaker and times, and when the current
corrections do not compose the accepted rows stand, as in the detail. A
malformed correction history fails the rebuild, as it fails the other
correction-aware projections, and `voiceColumns(for:)` then leaves only that
meeting absent. The timeline is
the longest live audio asset, capped at the meeting's length (a tail trim
shortens the meeting without rewriting the asset's recorded duration), or the
last turn, whichever is later.

Triggers delete a meeting's row on segment insert/delete or a change to its
meeting, speaker, channel, text or confidence (v66), times, finality or tombstone; a speaker insert, tombstone or
deletion; a
`transcriptRevision` bump; any correction insert, delete or update; and an audio
asset insert, delete or change to duration, supersession or tombstone.
`refreshTranscriptCorrectionSearchProjection`, the hook every correction,
revision, sync replay, audio trim, refine and transcript write already calls,
rebuilds the row in the same transaction; a rebuild that fails rolls back to its
savepoint and leaves the row dropped, so it never blocks the correction write. `voiceColumns(for:)` reads many meetings at
once and rebuilds missing rows ten meetings per write
(`voiceColumnsRebuildChunk`), which is also how libraries from before v61, and
every library after v66 empties the cache, fill in. On a 10 000-meeting library of
300 segments each that is 1 000 writes holding the writer 106 ms at p50 and
231 ms at p95 in a Debug build (D688, `VoiceColumnsRebuildBenchmarkTests`). Names, `isMe`, labels and the linked person (only
while that person is live) resolve from `speaker` at read time, so a rename or
a link never rebuilds. A meeting with nothing attributed keeps an
empty row and is absent from the result, like a tombstoned one. The cache is
not synced or backed up: replay and restore write segments, and the triggers
drop the row. ApplicationKit bins a loaded transcript the same way
(`MeetingVoiceColumns(speakers:segments:duration:count:)`) and maps voices to
tints with `VoiceCast(columns:)`. The raw-segment `voiceMixes(for:)` query is
retired: library rows draw the strip and the talk-share mirror averages its
`talkSeconds`.

The library observation reads the cached strips. A finished meeting without a
row has no strip until stored: `LibraryMeetingRows.uncachedVoiceColumns` names
it and the app's Library adapter stores it through `voiceColumns(for:)` in
chunks of 50, off the loop that publishes rows, queued once while it stays
uncached. A meeting still recording is binned in memory (`computeVoiceColumns`)
without writing and is never listed, because each segment drops its row again.
Tracking `meetingVoiceColumns` covers correction and audio changes, whose
triggers drop the row before the correction hook rebuilds it, and each store
(D649).

`meetingRows(startedIn:)` serves Today's talk time and day axis (D652): the
live meetings whose start falls inside the interval, plus one still recording
that began earlier, earliest first, each with its strip. Finished meetings go through `voiceColumns(for:)`, so a missing row
is stored; a recording is binned in memory and never stored, as in the
library.

### Ask cited lines (D677)

`askCitedLines(_:)` reads, per cited meeting, its start and who each requested
line reads as in the corrected transcript (`readableTranscript`, the voice
strip's attribution): a visible row by its own ID (a split part, or a merge
by its correction ID, which is also its search result ID), an accepted segment
by its first readable row. A split part nobody is heard saying is
reported as unattributed so it never borrows its segment's speaker. Tombstoned
meetings are absent; a suppressed line has no speaker, and a meeting whose
correction history cannot be read keeps its start without voices. It is an on-demand read for one answer's few
meetings, never observed.

`askOpenCommitments(segmentIDs:)` returns, in identity order, the confirmed
commitments (not done, dismissed or deleted) with any evidence segment among an
answer's cited line and accepted-segment IDs. `LoadAskEvidence` reads it beside
the cited lines and strips, on demand and never observed (D678).

### Brief lines (schema v62, D650)

`meetingBriefSource` remembers, per occurrence of an upcoming calendar event
(identifier plus start, because recurring events share the identifier), which past meeting
is its previous occurrence; `meetingBriefLine` caches what each person said in
it. `recordMeetingBriefSource(eventID:eventStartAt:sourceMeetingID:at:)` upserts
the choice and, unless the same source's lines are already built, builds them
in the same write; a nil,
missing or tombstoned source, or one that had not ended by the event's start,
clears the event instead, so an ongoing event never continues its own recording.
The same write prunes every source whose event started more than one day before
`at`.
`previousMeetingOccurrence(eventID:title:before:)` returns the most recent live
meeting started in the 180 days before the date and ended by it that carries the
event's identifier in `meeting.calendarEventID` (D683), unless a newer unlinked
meeting matches the title below; without one, or with an
invalid identifier, it returns the most recent such meeting, linked or not, whose title equals the event's
under `MeetingBriefLines.titleKey` (case, diacritics and spacing folded in
Swift, because SQLite cannot fold diacritics, and the leading ISO date of an
event-linked recording's title dropped through `TitleTemplate.withoutDatePrefix`,
D651). Repeated action-item texts are compared with `foldedKey`, which keeps
the date.

The builder reads the same readable rows as the voice strip and Meeting
Detail (`readableTranscript` over `readableRows`, D688): a quote is a row's
text, so an edited or merged line is quoted as the transcript reads it, and its
segment is the row's first accepted source. People are the live speakers with attributed
speech, most talk seconds first, at most six. Each keeps at most three lines:

1. owned action items of each recipe's latest live snapshot (the open-items
   rule, repeated texts stated once). A commitment confirmed from the item
   decides the status: `confirmed` is open with its due date, `done` is closed
   and `dismissed` is skipped; otherwise the checkbox decides. Time and segment
   come from the first evidence segment still readable, else segment NULL and
   time 0;
2. confirmed questions whose primary segment reads as that person: `open` is
   unresolved, `resolved` is closed, `dismissed` is skipped;
3. verbatim quotes while the person has fewer than two lines: the longest
   unused lines of at least four words, earlier first on ties, cut at a word
   boundary near 160 characters.

Pending lines win the cap inside a kind, and each person's lines are stored in
time order. The selection is the pure `MeetingBriefLines.select` in
PortavozCore; StorageKit only fetches its inputs, reading the source meeting's
questions through `meetingQuestion_on_sourceMeeting` (v62).

`meetingBriefLines(for:)`, for one `MeetingBriefLines.Occurrence` or a list,
reads the cache and rebuilds, in one write with a savepoint per source, every
source whose `linesBuiltAt` is NULL. A build that fails stores no lines and
still sets `linesBuiltAt`, so reads stay reads until the source changes again;
switching an occurrence to another source deletes the old lines in the same
write. A built source may hold no lines and is not rebuilt again. An occurrence
without a source or with a tombstoned one is absent. Names, `isMe`, labels and the canonical person resolve from
`speaker` at read time.
`observeMeetingBriefSource(for:)` observes one occurrence's
`MeetingBriefLines.SourceState` (source meeting and `linesBuiltAt`, nil without
a source) on the `meetingBriefSource` table, deduplicated, so a write for
another occurrence emits nothing and a cleared, rebuilt, replaced or forgotten
source emits once (D682).

Triggers clear the lines and set `linesBuiltAt` to NULL when the source
meeting changes: a segment insert, delete or change to its meeting, speaker,
text, times, finality or tombstone; a speaker insert, delete or change to its
meeting, name, `isMe`, person or tombstone; a `transcriptRevision` bump; any
correction insert, delete or update; a summary insert, delete or tombstone; an
action item insert, delete or change to its meeting, text, owner, completion or
tombstone; a question insert, delete or change to its meeting, status or
tombstone; a commitment source insert or delete; and a commitment change to
status, due date or tombstone, mapped through `commitmentSource`. A tombstone
deletes the meeting's source rows; a title change deletes only those whose
event identifier differs from the meeting's `calendarEventID`, because those
were chosen by title or relevance (v65 replaced the v62 trigger, D683); a hard
delete cascades. The cache is not synced or backed
up.

### Playback position (schema v63, D653)

`meetingPlaybackPosition` keeps one row per meeting the user has listened to:
the position in seconds, `heardAt` once playback has been heard to the end (D689), and
`updatedAt`. A meeting without a row has never been played.
`savePlaybackPosition(_:)` upserts the row; the last write wins whatever its
clock, so callers save in order, and `heardAt` is kept once set. `playbackPositions(for:)` reads any set of
meetings in one query, deduplicating IDs and leaving out tombstoned meetings;
restoring a meeting from the trash brings its position back and purging it
cascades. The row is user state of this Mac: it is neither synced nor backed up
and is outside every observed region, so a save never reloads the library or
Meeting Detail.

### Open to-do sources

`openItemSources(for:)` returns, for each live action item asked about, an
`OpenItemSource`: the speaker of its first evidence segment still in the
readable transcript and that segment's start, read through the same corrected
transcript the voice strip and brief lines use (`readableTranscript`, so a
reassigned line names its new speaker and a suppressed one yields to the next),
the owner, and the due date of the confirmed commitment the item became (none
for a commitment done, dismissed or not confirmed). The owner comes from
`OpenItemSource.attributing`, the PortavozCore rule Meeting Detail's margin
cards share (D687): the confirmed commitment's assignee when there is one (you,
a person by preferred name whether or not they spoke, or nobody when confirmed
unassigned or the person was removed), else the proposal's owner speaker only
when that voice is linked to a person, which is what confirming preloads; an
owner that was the evidence line's stored speaker follows a speaker fix on that
line, since it was read off the same diarization. `OpenItemSource` also carries
`proposedOwner` (the unconfirmed proposal's voice, including `isMe` and unnamed
remote speakers), `effectiveOwner` (`owner ?? proposedOwner`) and `isConfirmed`
(Radar settled the assignee, even as nobody). They only sort Today's
`Mine`/`Team` split and choose "said it" or "asked"; a surface names `owner`
alone (D687). Speakers come back
with `isMe`, label and display name; a deleted speaker reads as unknown. It is a
read on demand for the newest 20 open to-dos, the ones Today splits into Mine and
Team, never observed: attribution needs the whole corrected transcript, which an
observation would rebuild on every caption.

### Skill offer recency window and bulk dismissal

`proposedSkillOffers(limit:since:at:)` and `proposedSkillOfferIDs(since:at:)`
share one predicate and the same optional `since` recency bound (14 days by
default in `SkillOfferReviewSnapshot.defaultRecencyWindowSeconds`), so the
toolbar count is the real uncapped total while the review sheet stays bounded
(`defaultLimit = 20`). The snapshot keeps those IDs, and
`dismissProposedSkillOffers(reviewIDs:at:)` dismisses exactly them in one
transaction: an offer that arrives after the count stays.

### Speaker name proposals (schema v68, D694)

One `speakerNameProposal` row per meeting speaker records a name applied after
capture or a suggestion still waiting for a tap. Declined names live apart, in
`speakerNameDeclined` (primary key meeting + case/diacritic-folded name), so
they outlive the speaker IDs that re-diarization mints. A voice gallery holds
one voice per name, so the name also stands for the remembered voice.

- `applyAutomaticSpeakerName` refuses a transcript source and, in one
  transaction, checks the declined names, refuses a speaker that already
  carries a name, renames by compare-and-swap on the unnamed label, and
  upserts the `applied` row. A name never lands without its Undo.
- `undoAutomaticSpeakerName` deletes the `applied` row, clears the name only
  while the speaker still shows it, declines the name and applies the caller's
  rewrite to the current summary (a new snapshot on the original run), in one
  transaction.
- `replaceSpeakerNameSuggestions` replaces the meeting's `suggested` rows in
  one transaction, skipping a speaker with an `applied` row, a speaker no
  longer live, and any name declined in the meeting.
- `declineSpeakerNameProposal` deletes a dismissed suggestion and declines its
  name; `removeSpeakerNameProposal` deletes a row after Keep or a manual rename.
- `completeDiarizationJob` upserts the `speakerNamingPending` marker with the
  revision it publishes, in its own transaction; `completeSpeakerNaming`
  deletes it only for that revision, so a newer diarization stays owed,
  `deferSpeakerNaming` counts a held-back pass for that revision and returns
  the count, and `pendingSpeakerNamingRevision(for:)` reads it. A new
  diarization resets the count.
`speakerNameProposals(for:)` returns nothing for a tombstoned meeting. Rows are
not rewritten when the cast changes; ApplicationKit's
`SpeakerNameProposalPolicy` discards stale ones when they are read. Proposals
stay device-local (neither synced nor exported), and remote `MeetingSyncAggregate`
replays restore local proposals that still match the replayed cast.

### Meeting merge and audio directory holds (schema v75)

Migration `v75` (`Schema+MeetingMerge.swift`) adds three local, unsynced tables:

- `meetingMergeDismissal(pairKey TEXT PRIMARY KEY, dismissedAt DATETIME)` stores
  dismissed same-event merge pairs keyed canonically as `min(a,b):max(a,b)`.
- `audioDirectoryHold(relativeDirectory TEXT PRIMARY KEY, meetingID TEXT, expiresAt DATETIME)`
  retains a merged meeting's superseded `Audio/<uuid>` directory for a bounded
  recovery window (7 days by default). `MeetingStore.referencedAudioDirectories()`
  counts every hold as a reference, so orphan cleanup never offers a held
  folder; once `expiresAt <= now`, `RunAudioStorageMaintenance` reclaims the
  directory and deletes the hold row. While the merged copy is missing or
  unreadable (`audioReplacing(heldDirectory:)`), the folder and its hold stay. Permanently deleting the meeting deletes
  its held folders first. `meetingID` has no foreign key: a hold outlives its
  meeting's row until the folder is gone.
- `meetingMergeRelink(oldID TEXT PRIMARY KEY, newID TEXT)` maps the later
  meeting, its segments and its notes to their copies. It has rows only inside
  the merge transaction.

It also adds three nullable columns:

- `meeting.lastSessionEndedAt` travels as an optional envelope field.
- `meeting.contentStoredSince` stays local. It keeps the date the oldest part was
  stored, so the privacy receipt of a merged meeting never claims complete
  coverage for a part from before egress was tracked.
- `meetingSyncState.stagedAt` stays local. `CloudMeetingSyncCoordinator` writes it
  before it reads a meeting for upload, and nothing clears it, so an upload whose
  reply was lost still counts after **Remove this device**.

`MeetingStore.mergeMeeting(_:)` (`MeetingStore+Merge.swift`) executes inside one
revision-fenced SQLite transaction:

- Orders chronologically (`earlier -> target`, `later -> source`), refusing
  active recordings, pending/running processing jobs, overlapping sessions, or
  audio `settledAudioOwner` does not admit (an interrupted capture still owns
  its only files). `admitMeetingMerge` runs the same check before any file is
  repaired or written.
- Refuses a meeting that is or may be synced (`meetingMergeSynced`): an
  acknowledged generation, `stagedAt`, or the `MeetingSyncExposure` the caller
  must pass. That value comes from `CloudMeetingSyncSnapshot.exposure`: every
  meeting while consent is active or the transport state cannot be read, otherwise
  those with an attempt, record metadata, a deferred replay or a replay cursor.
  `MergeMeetings` reads it again right before the commit. A pending generation
  alone does not refuse, because every meeting has one even where sync was never
  on. Suggestions, preflight, admission and commit share the rule
  (`mergeRefusal`), and it is reported before any audio refusal.
- Refuses a meeting with no `audioDirectory` and no `audioAsset` row, live or
  tombstoned (`meetingMergeAudioElsewhere`). Audio does not sync, so it may be on
  another Mac. The preflight throws the same error, and
  `MeetingMergeCandidateInput.refusesMerge` keeps the pair from being suggested.
  A pair refuses with `meetingMergeTranscriptWithoutAudio` when one part has live
  segments but no `audioDirectory` and the other has a folder, in either order:
  applying a refined draft of the merged meeting would tombstone lines that no
  audio can restore. `MeetingMergeContent` holds that rule for suggestions,
  preflight, admission and commit.
  An interrupted capture (`meetingMergeCaptureUnfinished`) follows the same path, and
  so does audio still owed a transcript or voices (`meetingMergeTranscriptUnfinished`):
  a queued, running or failed import, transcription or diarization, or attention that
  no job explains. A transcription that failed with `processing.transcription.no_speech`
  is finished, and so is a capture whose channels are all silent.
  D736 lists the known false refusals.
- `renameMeeting(_:title:)` writes the title alone. A rename can stay open while a
  merge commits, and `save(_:)` would put back the audio folder, end and revision
  of the caller's older copy.
- Stores the later session's real end in `lastSessionEndedAt`, because `endedAt`
  follows the joined timeline. `Meeting.sessionEnd` is what the gap, the overlap
  check and the suggestion window of a further part use. A peer that omits the
  field does not erase it.
- Copies `source` rows into `target` with **fresh UUIDs** (never reparenting rows
  in-place) so the first sync after a merge never meets primary-key collisions,
  whether `target` or the tombstoned `source` arrives first.
- Copies the later meeting's egress events and generation runs.
- Unifies `isMe == 1` and matching `personID` speakers, then speakers whose
  normalized name is unique in both parts unless both already have different
  people, mints sequential labels
  for anonymous speakers, shifts copied `segment`, `SegmentWordsCodec` word
  timings, `contextItem` (plus a continuity gap note), and `companionCard` /
  `companionCardEvidence` timestamps by `+delta`. The gap note arrives already
  localized from the app.
- Keeps card evidence at the merged revision. Evidence that is stale, corrected or
  has a missing line is dropped, because replay rejects it on another Mac; the
  card stays.
- Excludes the result from Spotlight and Siri when either meeting was excluded.
- Moves confirmed history to the merged meeting (`MeetingMergeHistory`):
  commitments, decisions, topics, decision-topic links, questions and blockers,
  with their events. Meeting, segment and note identities follow
  `meetingMergeRelink`, and current evidence takes the merged revision; evidence
  that was already stale, or that cites a corrected line, keeps its old one. The
  earlier meeting's rows map to themselves and follow the same rule. Item identities, wording, status and
  dates do not change. The immutability triggers admit only those mapped
  changes, and only while the mapping table has rows. These rows do not sync.
- Invalidates only derived
  projections (`voiceColumns`, `meetingBriefSource`,
  `skillOfferProposal`, `meetingMemoryGraph*` edges, corrected search projection),
  replaces `target`'s `audioAsset` rows atomically with the new sibling
  `"Audio/<uuid>"` directory, retires `target`'s import authority (the merged
  file is not the imported copy), sets `target.transcriptRevision`
  above both parts, resets the summary readmission count, and tombstones `source`
  (`deletedAt = timestamp`).
- Cancels the target's no-speech transcription job, whose retry would transcribe the
  whole merged file. A failed summary stays until the summary the merge requests is
  committed, which cancels it (`settleReplacedSummaryJobs`). A summary that waits for a
  recording or for host pressure is active work, so the merge waits for it. A missing
  `language` is taken from the source.
- Runs the post-meeting action at most once in total: a claim the target holds stays,
  and one the source really used is copied to it (`carryPostMeetingAction`). First,
  `keepCompletedImport` writes the `import-completed` row of either part that was
  imported before that row existed, from the `audioImportInput` the merge deletes.
- Merged assets carry their `sha256`, and stay `silent` when no part of the channel
  has a sample other than zero.
- Clears `heardAt` when audio was added; the position stays.

Audio retention counts a merged meeting from the creation of its merged capture
asset. Compressing that audio later does not restart the count.

## Date-limited retrieval

`search`, `searchSemantic` and `searchNotes` take an optional half-open
`AskDateRange` applied in SQL to every correction lane. A dated semantic search
scans the vectors of those meetings directly, because the in-memory vector pack
holds no dates. `datedEvidence` returns the moments behind the user's commitments
or the decisions, confirmed or not yet reviewed in the latest summaries, without
dismissed, superseded or reversed records.
Without such a subject it returns the longest moments of each meeting in turn.
