# Spec 06 — macOS App (portavoz-app + packaging scripts)

Status: implemented, signed with Developer ID, and used in real meetings; public release 1.0.0 independently notarizes and staples both the app bundle and DMG. Its payload is now also verified to be readable by the installing account and to resolve the bundled Apuntador classifier from inside the app; 1.0.0 itself fails that gate and crashed at the first recording on any other Mac (D535). D74 keeps a clean-Sequoia Homebrew install as explicit field validation instead of treating notarization as launch proof. Decisions: D20 (SPM + script, no checked-in Xcode project), D23 (packaging), D10 (distribution), D40 (evidence-first launch recovery), D43 (atomic Stop handoff), D44–D60 (application workflow, feature-state ownership/mutations, scoped Library/Insights/Meeting Detail reads, and inward product/read policy), D61 (implemented package boundaries only), D62–D73 (atomic generated artifacts, enforced meeting-content data-egress verticals, audio-first and role-specific model readiness, app-scoped Whisper preparation, and capability-driven intelligence setup), D74 (independent app/DMG notarization evidence), D75 (store-receipted egress and Meeting Detail privacy receipt), D76 (redacted support export, processing recovery, and content-free signposts), D77 (typed recording failures and app-owned recovery), D78 (measured App Sandbox defer gate), D79–D85 (measured detail, retrieval, waveform, and Spotlight scale), D86 (explicit canonical people), D87 (typed overview evidence navigation), D88 (explicit local claim feedback), D89 (decision evidence navigation), D90 (action-item evidence navigation), D91 (role-separated Apuntador evidence navigation), D97 (provisioned opt-in CloudKit composition), D98 (resident menu-bar ownership), D99 (whole-library backup ownership), D100 (shared Ask workflow and presentation state), D101 (first-run, local-receipt, and meeting-preparation ownership), D102 (PlatformKit security/permission composition and executable read convergence), D104 (application-owned post-capture policy), D105 (application-owned review documents and participant voice memory), D106 (application-owned local voice enrollment), D107 (application-owned speaker-name admission), D108 (application-owned local-provider discovery), D109 (application-owned Settings device resources), D110 (application-owned pre-meeting reminder resolution), D111 (application-owned Meeting Detail metadata suggestions), D112 (application-owned Meeting Detail audio coordination), D113 (catalog-verified model readiness), D114 (executable dependency and presentation boundaries), D115 (honest private-iCloud receipt disclosure), D121 (bounded live-transcription hot attachment and explicit translation state), D123 (long-outage Stop affordance and capture-shape support evidence), D127 (audio-priority Stop recovery), D128 (explicit live-translation lanes), D129 (reader-owned live transcript position), D130 (unhinted automatic Refine), D131/D142 (bounded temporal live-caption bleed admission and view-only paragraphs), D132 (cast-grounded summary owners), D133 (stable split lineage), D135 (regenerable enhanced notes), D143 (deterministic bilingual Library search and exact hit seeks), D144 (reversible role-aware clear playback), D287/D302 (pure clear-playback volume schedule, ordered on the timescale it is delivered on), D145 (exact-first Library semantic augmentation), D157–D189 (pure resource policy, generation-fenced residency, one composition owner, pinned model-family leases, pressure-driven idle release, capture-exclusive Whisper/MLX admission, bounded persisted-level presentation, signal-driven bounded live translation, recording-scoped bounded live Apuntador generation, signal-driven bounded live-summary delivery, deterministic generated-intelligence admission, observational clipping evidence, policy-owned live-caption presentation bounds, route-cancellable bounded waveform delivery, one shared bounded semantic-indexing flight, capture-prioritized semantic checkpoints, signal-driven semantic maintenance, capture-safe existing-library sync admission, staged whole-library backup checkpoints, crash-safe stage ownership, bounded backup-destination identity, durable publication evidence, strict staged-source adoption, successful-publication source checkpoints, fail-closed pending-publication reconciliation, durable typed backup failure outcomes, and fail-closed launch continuation), D224–D234 (Meeting Detail decomposition, correction editing, derived-artifact lineage, correction-aware export, and protected private-sync convergence), D238 (source-bound commitment-review read foundation), D273 (signal-driven typed memory-graph projection), D319 (fail-closed database launch recovery), D331 (explicit correction-aware Apuntador refresh), D332 (explicit semantic asset preparation), D357 (fail-closed encrypted voice identity recovery), D384 (bounded progressive Ask UI), D385 (selected local-engine manual Ask), D386 (explicit Ask source UI and ownership), D387 (one-request direct-Web Ask UI), D388 (pull-based cited interview assistance), D389 (typed raw-note Ask UI), D640 (Ask without a Dictations source), D427 (one content-free owner-fed background-work projection with recording priority), D431 (provider-neutral live Apuntador admission on Tahoe).

Library navigation uses full-width, labeled destinations with semantic selected
state rather than compact icon tiles. Import progress keeps the other
navigation controls reachable. The no-selection workspace offers explicit
Record/Return and Ask actions through the same route owner, with adaptive
horizontal/vertical layout and opt-in transfer copy. It does not start work
until an action is chosen. Meeting selection keeps native sidebar keyboard
selection with the board's raised card in place of the native highlight, which `SidebarNativeHighlightOff` turns off (D668); voice-mix cues and all existing route/control identifiers remain intact.
Settings category buttons share readable ink type, restrained selected tint,
and adaptive Light/Increased Contrast borders; their accessible name is the
category, their subtitle is a hint, and selected state is semantic rather than
color-only. Arrow keys walk filtered sidebar categories, `Return` or `Escape` in
the Settings search field (`settings-search-field`) selects or clears search,
and Settings sheets apply explicit paper backgrounds, localization, `Cancel`/`Escape`
shortcuts, and VoiceOver grouping across model pickers and progress states.
Summary-engine help says Apple requires Apple Intelligence and describes the
provider-neutral live checkpoint and optional refinement by the selected local
engine. Apple readiness
copy promises on-device processing, not a specific compute unit or an absence
of operating-system asset preparation.

D433 additionally owns provider-neutral rolling-summary checkpoints, optional
selected-provider refinement, and exact-revision live-translation admission.

D403 additionally owns exact-ID production-sync qualification packaging.
D190 distinguishes intentional cancellation from owner-leased worker death.
Additional decisions: D320 (structured First Listen and SpeechAnalyzer
lifetime), D321 (durable Skill retry identity and visible recovery), and D322
(event-scoped resident pre-meeting brief proposals), D323 (exact Reminder Draft
permission/effect), D324 (honest Start/Stop App Intents), and D325 (bounded App
Entities with exact reversible routes), and D326 (one availability-shaped
protected Spotlight generation).
D327 adds a review-first system email-composer handoff; D328 adds exact
one-shot secret-Gist publication with a pre-transport duplicate fence; D434
adds one review-first GitHub issue from an exact pending action item; D333
derives Skills privacy disclosure from the executable capability contract.
D435/D436 add the closed standing pre-meeting brief authority and its
signal-driven crash-safe macOS execution owner. D437 adds its bounded bilingual
control/history surface and millisecond-canonical relaunch identity. D439 makes
unexpected reconciliation failure observable to explicit controls, preserves
the exact pending scope for a later real signal, and fences stopped workers.
D441 gives each explicit reconciliation caller a cancellation-safe waiter that
can leave without cancelling or delaying the shared process owner. D443 makes
capture preemption re-read the shared current capture state so an out-of-order
active-phase task cannot suspend work after recording already ended.
D373/D374 compose exact-Skill and rolling update-time activity filters at query
time while keeping the Settings window bounded and generation-fenced.
D384 makes full Ask latest-submission-wins, displays bounded cumulative answer
snapshots, caps per-window conversation retention, and uses an isolated Swift 6
deinitializer so a closed window cancels without unsafe actor access.
D385 late-binds manual Ask only after `AppServices` finishes initialization.
The router samples the current explicit local engine for each request and maps
the same exact citations into a provider-neutral grounded answer. Apple
Foundation Models requires Apple Intelligence; configured loopback Ollama and a
verified embedded MLX installation work without it. MLX reuses the
single process-owned runtime and resource ledger. Duplicate router installation
is inert rather than process-fatal. Ask and the command palette share outcome
presentation: unavailable, failed, and timed-out generation have distinct
localized guidance while the exact passages stay navigable. Automatic live
Apuntador now uses D431's bundled bilingual detector with or without Apple
Intelligence;
Foundation Models is an optional challenger/answer lane rather than its
availability gate.
D386 gives the full Ask conversation an explicit Library / one Meeting / Web
source selector. Meeting selection comes from one bounded 20-row local catalog,
is never inferred, and is captured with each pending and completed exchange.
Oversized, duplicate-identity, or blank-title catalog responses fail closed.
Changing source or exact meeting cancels and generation-fences pending work.
Web never falls back to Library. The command palette stays visibly Library-only.
D387 makes that Web choice a direct-page surface. The question and URL fields
jointly authorize one toggle; editing either invalidates consent, submit consumes
it, and changing source cancels the in-flight request. Production presentation
accepts remote HTTPS only, while temporary-store real-app tests accept the
loopback fixture. That disposable identity installs a checksum-validated
canonical `URLProtocol` only when the Web journey explicitly forwards the
runner's public fixture payload; it opens no loopback listener, while the
package integration lane retains real HTTP coverage. Pending/completed Web
exchanges retain a host badge, direct links, observed date/freshness,
truncation, and typed source failures separately from meeting citations. Every
new control and evidence row has a stable
`ask-web-*` or `ask-*-source-web` accessibility identifier. The Web-specific
state, view, and client contracts are split from the bounded core Ask model;
window closure still cancels both meeting and Web work.
D388 adds **Interview** to the toolbar only while the visible recording surface
is active. Enabling it does not change capture; it exposes the exact current
system/room question and relabels the existing finite objectives panel. The
recording-scoped `RecordingInterviewAssistModel` owns question revision,
generation, typed unavailable/insufficient/failure/timeout presentation, and
cancellation. **Find grounded answer** is the only generation trigger. The
panel renders exact transcript citations with speaker role and timestamp, and
keeps the question/evidence readable when the selected local engine cannot
answer. Stable `recording-interview-*` identifiers cover the toggle, panel,
question, action, lifecycle states, answer, and numbered evidence. Stop and
recording reset disable the mode and clear all ephemeral answer state; nothing
is promoted to a user note or external action. Every admitted objective row is
also a stable UUID-keyed target in the compact assist scroll. The recording
surface centers only a newly inserted row, so the user immediately sees what
was accepted without moving the viewport for duplicates, rejected input,
check-off, removal, or reset.
D389 adds **Notes** as a fourth explicit source in the full Ask
conversation. `AskModel` keeps pending and completed note citations in a
separate typed collection, cancels and generation-fences them on source or
question change, and never calls the transcript or Web client method. Pending
and final note rows display localized local authorship plus exact meeting and
offset, and select the owning meeting at that timestamp. The source status
discloses that only explicit local raw notes are searched and AI-enhanced notes
are excluded. Stable `ask-source-notes`, `ask-*-source-notes`,
`ask-pending-note-citation-*`, and `ask-note-citation-*` identifiers extend the
existing Ask journey without another app launch. Temporary-store composition
uses the production v45 FTS adapter and a delayed deterministic answerer;
production samples the same Foundation Models/Ollama/MLX resolver as other
manual Ask lanes without provider fallback.
Ask has no Dictations source (D640): its picker offers Library, Meeting,
Notes and Web.
D390 adds an independent per-recording **Proactive** toggle and pause/resume
control on every supported macOS version. `RecordingProactiveAssistModel` owns
only ephemeral enablement, deduplication, throttle, and inert cards produced by
the pure source-closed policy; it creates no model, Web, persistence, or effect
work.
D192 records closed Ask operation/stage/milestone/outcome values through one
content-free Points of Interest adapter.
D193 lets only the resource-benchmark process observe that same closed stream
and publish a strict content-free Ask pipeline sidecar per measured run.
D196 keeps product Ask corpus-read-only and moves disposable benchmark corpus
preparation outside the measured request.
D197 gives Ask and Library one typed semantic-readiness view and makes the
signal-driven supervisor the sole product corpus writer.
D198 prevents that writer from publishing across a concurrent transcript
correction, replacement, or deletion.
D199 requires one valid embedding compatibility profile before semantic
maintenance or reads and rebuilds incompatible derived vectors through the
existing `NULL` cursor.
D200 adds independent durable semantic-maintenance scheduling, bounded retry,
and lease-expiry relaunch recovery without changing meeting lifecycle.
D238 adds an independently observed, source-bound commitment-review projection
without adding a user-facing confirmation surface. D239 adopts that projection
as a separate evidence-first Meeting Detail confirmation surface routed through
one ApplicationKit use case and narrow repository.
D243 extends that same repository with an explicit source-link command. The app
composition adapter can append a later meeting's active evidence to an existing
open commitment without exposing StorageKit to presentation. No current SwiftUI
action invokes it. D244 adds only a pure Core suggestion policy; app target
loading, semantic-query composition, confirmation affordance, and chronology
presentation remain unimplemented. D245 adds a public review-only
quality pack. D246 adds a bounded, non-serving ApplicationKit observation
adapter over installed semantic assets and the existing query port, but the
`portavoz-app` composition root does not construct or invoke it. There is still
no scene state, SwiftUI affordance, automatic link, model download, or visible
commitment-link behavior.
D247 composes the observer only in the development CLI against per-case
scratch stores. It does not add an app service, menu command, background job,
SwiftUI state, model download, or user-library access, so macOS product
behavior remains unchanged.
D201 lets full Ask publish exact citations while semantic refinement and local
generation continue, with generation-fenced progress and cancellation.
D222 freezes Meeting Detail interactions and measured behavior before
decomposition. D223 makes `MeetingDetailScene` the sole route composition
owner. D224 extracts explicit header, trust, and generated-document sections
without giving child presentation types model, service, or store access. D225
adds one correction-ready transcript reading snapshot and extracts transcript
and chapter presentation without moving correction policy into SwiftUI. D226
extracts playback behind immutable values and explicit audio intents. D227
extracts secondary actions, the review rail, and Companion behind the same
boundary, then replaces unrelated modal booleans with scene-owned typed
presentation routes. D228 completes the decomposition with a short-lived
route-level effect coordinator, a modal host, focused notes and Refine review
sections, and one cross-section playback-navigation owner; the compact root
retains only route projection and observation lifecycle while the scene keeps
route and preference mutation. D229 adds the pure correction composer behind
the same ApplicationKit snapshot while keeping current Meeting Detail reads on
accepted content. D230 adds typed durable correction history behind that same
boundary without changing any visible Meeting Detail row, product consumer,
or correction-editing capability; private meeting aggregate v2 transports the
history without changing the accepted-only presentation policy. D231 adopts
current-revision text and speaker corrections only in Meeting Detail through
one focused, accessible editor with immutable original evidence, append-only
history, and durable Undo; every other transcript consumer remains
accepted-only. D232 adds explicit split, pairwise adjacent merge, hide-as-noise,
hidden evidence review, and durable restore to that same value/action boundary.
It does not let SwiftUI infer targets or mutate accepted transcript rows.
D233 carries the effective correction revision through the same application
snapshot. Meeting Detail marks older summaries and Apuntador cards stale,
disables their evidence as current proof, clears generated chapter/title/recipe
suggestions when the overlay changes, and offers an explicit summary Regenerate
action. Regeneration composes corrected rows and maps evidence back to immutable
accepted source IDs. The correction action itself starts no model or indexing
work, and the UI does not pretend corrected text is already searchable.
D331 adds one section-level refresh beside stale Apuntador cards. The route sends
the corrected generation material through a typed ApplicationKit action and
shows bounded progress without letting the rail reach AppServices or StorageKit.
A successful complete pass replaces the observed card snapshot; unavailable,
cancelled, incomplete, lineage-stale, and persistence-failed passes retain the
old cards and publish localized recovery text through the existing detail error
surface. The stable `detail-apuntador-refresh` identifier and a disposable-only
success adapter exercise the real storage observation in XCUITest.
D234 routes every explicit meeting-document action through one correction-aware
ApplicationKit projection. Meeting Detail exposes a disabled-until-relevant,
opt-in provenance control in its export menu; the choice is route-local and is
forwarded as an immutable document option to Markdown, PDF, SRT, WebVTT, and
Gist preparation. SwiftUI does not compose corrections or inspect storage.

D147 additionally binds release admission to the content-free reliability
ledger described below.
D148 adds the process-wide content-free resource measurement described in
Composition; it observes current work without adding governor policy.
D149 adds the fail-closed multi-host baseline evidence boundary described in
the same section; it remains tooling-only and does not affect app scheduling.
D150 adds the native Release idle/recording/Stop/Refine/Summary/Ask,
standalone-indexing, recording-plus-indexing, and recording-plus-batch
collectors and their
benchmark-only storage-isolation exception; no production launch or scheduler
reads evidence. D151 gives MLX/GPU inference its own explicit single-flight lane
without coupling it to Apple Foundation Models/ANE work. D152 adds one
ApplicationKit semantic-index operation and reuses it in both indexing resource
cells without changing Ask or Library scheduling. D153 requires the
composition root to resolve microphone authorization before any recording
runtime constructs or warms an AVAudioEngine input graph.

## Structure

`portavoz-app` is an SPM `executableTarget` (SwiftUI + Observation, @MainActor). Every bundle stamps `PortavozBuildReleaseDate` (UTC ISO 8601; `PORTAVOZ_BUILD_RELEASE_DATE` or the build time, required by `make-release.sh`) for the Pro license rule in D708. `scripts/make-app.sh [--release]` builds it with SwiftPM's native build system (`PORTAVOZ_SCRATCH` and `PORTAVOZ_SWIFT_JOBS` optionally set the scratch path and job count) and wraps `dist/Portavoz.app`: embeds the MLX `mlx-swift_Cmlx.bundle` from `scripts/build-mlx-metallib.sh` (a release fails without a valid metallib, a debug build warns; D693), Info.plist (usage descriptions in English: mic, system audio, calendar, Desktop/Documents/Downloads/removable volumes folders), embeds `Sparkle.framework` + rpath, exports `Resources/Localization/Portavoz/*.xcstrings` to `Contents/Resources/{en,es}.lproj/{Localizable,InfoPlist}.strings`, declares `CFBundleDevelopmentRegion=en` + `CFBundleLocalizations=[en, es]`, signs all four Sparkle helpers (`Downloader.xpc`, `Installer.xpc`, `Autoupdate`, `Updater.app`) fail-fast before `Sparkle.framework` (a missing or unsignable helper stops the build), hardened runtime (`--options runtime`) + `--timestamp` with real identity + entitlement `com.apple.security.device.audio-input` (without it, the hardened runtime blocks the mic). **No sandbox.** `--release` writes `dist/Portavoz.app.dSYM` from the bundled executable, refuses to continue when it has no debug info, and strips local and debug symbols (`strip -x -S`) before signing; `make-release.sh` keeps that dSYM under `dist/dsym/`.

### Database launch state (D319)

`PortavozApp` owns one `AppLaunchModel`, not an eagerly infallible
`AppServices`. On ordinary launches, the model opens and migrates `MeetingStore`
asynchronously off `@MainActor` via `AppServices.openMeetingStoreOffMainActor(storagePolicy:)`
before composing `AppServices`, keeping startup deterministic without blocking the main
thread; `AppServices` binds that authority before installing telemetry or
constructing any other owner. The root renders
`ContentView`, commands, Settings, and the live menu-bar model only from a
complete ready graph. Opening and database-unavailable states render no normal
feature control; only readiness starts pressure/search/reminder/sync/backup,
recording/job recovery, provider discovery, and legacy-dictation retention, once.
File-write and process maintenance helpers (`SupportDiagnosticsSection`,
`CommandLineToolModel`, `LifecycleMeetingSyncClient`, and `MeetingPlayer`) also
perform disk I/O off `@MainActor`.
Meeting Detail supports review-first issue creation for both GitHub and Linear
(`LinearIssueCreateSkill`), persisting each confirmed link in `exportedIssueLink`
for closed-loop follow-up. Commitment Radar renders cached remote issue status
badges with an explicit on-demand **Check issue status** control
(`radar-check-issue-status`, never auto-polling, receipted in `dataEgressEvent`)
and offers one-click local completion when an issue closes remotely, while
Pre-Meeting Briefs surface open, overdue, and recently closed tracked follow-ups
with jumps to their exact transcript moment. Settings › Your data includes opt-in
automatic Markdown vault sync (`MarkdownVaultAutoSyncModel`) for Obsidian/Logseq
folders.
A note that uses CRLF line endings keeps them byte-for-byte, so an unchanged
meeting merges to the same bytes and the note is not rewritten.
An automatic sync requested while a pass is running keeps its recent-meetings
limit, so it never turns into a full-library export.

The database-unavailable view is one bilingual, keyboard-accessible SwiftUI
surface available on every supported macOS version. Its stable
identifiers are `launch-recovery-retry`, `launch-recovery-save-copy`, and
`launch-recovery-export-diagnostics`. Native panels choose the output
directory/file. Diagnostics omit paths and raw errors; recovery reads the
source without modification and publishes only a verified non-overwriting
copy. A temp-store-only simulation drives the complete English/Spanish
XCUITest journey and cannot redirect or fail a production authority.

- Signature: by SHA-1 of cert (`PORTAVOZ_SIGN_IDENTITY`), because two certificates share one name during a renewal. When a provisioning profile is supplied, `make-app.sh` runs `scripts/verify_signing_identity.mjs` before compiling: the identity must be the SHA-1 of a valid certificate, issued by Developer ID G2 and listed in the profile (D740).
- `make install`: rejects a production provisioning profile, renames only a local-entitlement bundle to `Portavoz Dev`, re-signs it with Hardened Runtime and a secure timestamp, deep/strict-verifies `dist/Portavoz.app`, copies it to `/Applications/Portavoz Dev.app`, deep/strict-verifies the installed copy, and registers it without launching it. It never writes `/Applications/Portavoz.app`. Disposable validation launches explicitly with `open -na '/Applications/Portavoz Dev.app' --args -use-temp-store`; an ordinary manual Dev launch still selects the shared default library, not an isolated Dev database (D556).
- `make production-sync-qualification-app`: requires one clean exact version/build/commit checkout, a real signing identity, and the matching production profile. It materializes the profile-owned macOS App ID and developer-team entitlements, preserves `app.portavoz.mac`, changes only the display name, re-signs and re-verifies the bundle, then leaves `dist/Portavoz Sync Qualification.app` uninstalled and unregistered for direct execution by the isolated two-Mac evidence workflow (D403).
- The **real-app production-sync qualification** mode (D404) admits only the wrapper's two inert AppKit key/value pairs, one `-use-temp-store`, and one exact hidden manifest/workspace/role/stage/timeout tuple; every additional or reordered argument fails closed. Its synchronous watchdog also requires the wrapper-sanitized environment to contain no inherited `PORTAVOZ_*` override and exactly one UUID-named role-local shell database path. The manifest and each stage bind the main executable, outer code-resource seal, embedded production provisioning profile, and contract digests, so either Mac rejects a copied or post-initialization variant before app launch. It starts from an inert SwiftUI shell without installing notification/App Intent launch plumbing or constructing ordinary `AppServices`, then uses the real CloudKit lifecycle/platform over role-local scratch stores and the fixed public EN/ES corpus before exiting after one owner-written receipt. Role B's push stage registers for APNs, writes a content-free live-stage marker, and waits without polling; role A must consume that marker before publishing, and only the delegate's remote-notification path initiates the qualifying synchronization. Normal app launches never parse a manifest, construct this scratch lifecycle, or write qualification evidence.
- `make-dmg.sh`: with `PORTAVOZ_NOTARY_PROFILE`, first verifies the embedded CloudKit profile and exact signed production capabilities, then archives the app, notarizes/staples/validates it, creates the UDZO DMG + `/Applications` symlink, and separately signs/notarizes/staples the image. Apple-issued direct-distribution profiles may authorize iCloud services with `*`; the verifier accepts that profile form but still requires the signed app to narrow its service to exactly `CloudKit`. `verify-distribution.sh` mounts the final DMG, copies the app out like Homebrew Cask, independently requires codesign, stapler, Gatekeeper, and CloudKit-profile acceptance, and can emit a content-free distribution receipt only after every boundary passes (D147).
- `make-release.sh <v>`: requires a Developer ID identity, notary profile, and Developer ID CloudKit/APNs provisioning profile; stamps version, DMG, `generate_appcast --account portavoz` (dedicated EdDSA key — the default from Keychain is for ANOTHER project), cask with sha256 → `dist/release/`.
- Sparkle 2.11 (`D733`): menu "Check for Updates…" / "Buscar actualizaciones…" (`SPUStandardUpdaterController`); `SUFeedURL` points to the GitHub release appcast; `SUAllowsPackageUpdates = false` is always written (Portavoz ships only `.dmg` bundles, never `.pkg` installers); when `assets/sparkle-public-key` is non-empty (required for `--release` builds), `make-app.sh` writes `SUPublicEDKey`, `SUVerifyUpdateBeforeExtraction = true`, `SURequireSignedFeed = true`, and `SURequireFeedBundleIdentifier = true`, keeping Sparkle's default 20-day signed-feed expiration and Developer ID key-rotation fallback. Because `make install` rewrites `CFBundleIdentifier` to `app.portavoz.mac.dev`, `Portavoz Dev.app` rejects validly signed production `app.portavoz.mac` feeds by design; Sparkle skips that check once feed signatures have failed for the 20-day expiration.

### Verified model composition (D113)

`AppServices` constructs one process-wide `ModelStore` and
`VerifiedModelLifecycle`. Engine loaders, Settings inventory, MLX summary
resolution, Import, durable post-capture work, participant-voice extraction,
and support diagnostics share that composition. Readiness means every artifact
in the exact catalog revision passed SHA-256 verification; neither a model
directory, one expected filename, nor aggregate byte counts are accepted as
proof. Successful evidence is cached by descriptor ID and revision to avoid
re-hashing multi-gigabyte weights for each consumer, while missing/corrupt
results remain re-checkable and explicit install/remove/invalidate operations
fence older checks. Install and remove operations for one descriptor execute in
invocation order, and any waiter whose check was superseded resolves the current
result instead of surfacing stale readiness. Cancellation before publication
stops preparation; cancellation after verified publication remains success.

Settings performs integrity checks asynchronously and shows a localized
checking row instead of briefly offering a false download state. A disposable
XCUITest launch receives a unique empty model root, so clean-install assertions
cannot inspect or mutate host models. The initial check never gates app launch
or audio capture.

### Executable dependency and presentation boundaries (D114)

The macOS app and CLI are executable composition roots. They connect
ApplicationKit workflows to concrete StorageKit, ModelStoreKit, capture,
transcription, diarization, intelligence, playback, integration, and platform
adapters. ApplicationKit owns use cases, durable workflow coordination, policy,
and narrow capability ports; it does not import executable presentation code or
construct app-specific adapters.

SwiftUI `View` types remain presentation-only: they render observable state and
send intents through injected models or application clients. Repository-wide
source tests reject concrete capability construction, direct `MeetingStore`
calls, and imports of lower-level persistence, audio, calendar, networking, and
security frameworks from those views. Concrete construction is limited to the
two executable roots, nonvisual live capture process owners,
diagnostics, and benchmarks. A package-graph test also asserts the complete
internal production dependency graph so a new dependency cannot silently
reverse a boundary.

### CloudKit signing and launch boundary (D97)

Ordinary `make app`, `make install`, and XCUITest builds use
`packaging/portavoz-local.entitlements`: microphone and Calendar remain
available, while restricted CloudKit/APNs capabilities are absent and Sync
truthfully reports that the build is not provisioned. `make install` rejects a
production profile because it deliberately changes the bundle identifier to
`app.portavoz.mac.dev`. Provisioned release or qualification construction
selects the tracked production entitlements, embeds the profile at
`Contents/embedded.provisionprofile`, and runs
`verify-cloudkit-capabilities.sh` after signing. That gate decodes the signed
app, profile, and Info.plist; requires exact `app.portavoz.mac`, the profile's
matching `<application-identifier prefix>.<bundle identifier>`, matching native
macOS App ID and developer-team entitlements in the final signature, exact
`iCloud.app.portavoz.mac`, CloudKit, Production, and production-push values;
and rejects an expired or conflicting profile. Public release creation requires
that profile plus real signing and notarization credentials; the same gate runs
before notarization and against the app copied from the final DMG. The separate
D403 sync-qualification artifact keeps the exact production identifier under
`dist/`, is never installed or registered beside the stable app, and creates no
sync receipt merely by building.

### App Sandbox capability state (D78)

The shipping bundle has Hardened Runtime but no App Sandbox entitlement. This
is a measured feature-parity decision, not an omission presented as privacy.
`scripts/run-sandbox-capability-spike.sh` compiles the same minimal probe into a
Developer-ID-signed sandboxed app and a non-sandboxed control, verifies both
signatures, runs a loopback fixture, and writes the comparison to
`docs/evidence/app-sandbox-capability-spike-20260716.json`.

On the measured macOS 26.5.2 host, the sandboxed variant writes in its
container, denies direct and child-process reads/writes of a dedicated legacy
Application Support fixture, and allows an AVAudioEngine mic graph, Keychain
round trip, Carbon hotkey, loopback network client, and Core Audio process
catalog. The spawned process runs but inherits the sandbox. Both variants create
the private tap/aggregate/IOProc and start/stop the full graph, proving
structural setup compatibility. It does not replace a real product capture
under LaunchServices/TCC. Shortcuts, Accessibility, and Calendar checks are
observational.

Current product blockers are concrete: app defaults would move into its
container while the CLI/MCP still open legacy paths; `RecordingsLocation`
persists a plain absolute folder path rather than a security-scoped bookmark;
existing model/audio/voice data need reversible migration; and `make-app.sh`
does not configure Sparkle's sandbox installer launcher and communication
requirements. A future adoption must additionally prove real process-tap
capture, configured post-meeting Shortcut, EventKit
permission, panels/bookmarks, model preparation, and Sparkle update install in
a separately signed product build. The production bundle remains non-sandboxed;
D97's restricted CloudKit/APNs capabilities do not change the D78 decision.

## Composition — `AppServices` (@MainActor @Observable)

DB (`MeetingStore`) + lazy shared engines: `transcriber` (Parakeet),
`diarizer` (with voiceprint if it exists; `invalidateDiarizer()` after
enroll/delete), and `whisper` (runtime loaded only for Refine/Import).
`modelsState` drives visible live-model preparation. Parakeet and pyannote each
have an independently retained, process-scoped task: concurrent callers join
the exact verified capability instead of loading another bundle. Parakeet
publication and first use are atomic, and every recording, durable
first-pass, onboarding, or benchmark borrower receives an exact-engine
active-use lease.

Recording claims a hot lease without loading and starts audio immediately
through bounded per-channel live feeds. When Parakeet is cold, a
recording-scoped attacher joins the process-owned verified load after capture
starts and connects the active session when it completes (D121/D162). Durable
first-pass recovery requests Parakeet only; Refine/Import request
pyannote only at their attribution boundary and never acquire live Parakeet as
a side effect. Whisper Turbo/Compact preparation has its own app-scoped
serialized task and observable state. Settings can proactively
start/retry/delete a variant; the task survives that window, Refine/Import join
it, and successful completion retains only an opaque verified token until
runtime allocation. The heavyweight runtime keeps its two-minute idle-release
policy. Library, Insights, and Meeting Detail receive storage-independent
updates from query-scoped Store observations; no app feature consumes a global
`libraryVersion` counter.

### Background activity center (D427)

`AppServices` constructs one `BackgroundWorkCenterModel` immediately after the
authoritative store opens and before composing the five publishers it observes:
interrupted-recording recovery, durable post-capture processing, Spotlight,
semantic indexing, and memory-graph projection. It is a process-lifetime
`@MainActor @Observable` presentation projection, not a sixth worker. It owns no
`Task`, timer, persistence, polling loop, scheduler, model runtime, or store
query. Each real owner keeps its existing coalescing, lease, wake, and replay
authority and emits typed events through injected closures.

Per-owner monotonic tokens fence an older processing or maintenance completion
after a newer run begins. The projection admits only closed phase, stage,
outcome, failure-category and aggregate-metric values plus attempt and retry
timestamps. Meeting IDs, titles, transcripts, notes, paths, model data, owner
strings, and raw errors never enter it. Post-capture's quarter-lease heartbeat
is still only durable liveness; the UI never converts it into percentage
progress.

Settings shows a searchable **Background activity** section inside Data & privacy
with one row per owner. Running work uses an indeterminate progress indicator. Safe aggregate
counts, attempt number, localized retry time, and closed failure reason remain
visible after settlement. Owner-specific actions call only the existing owner:
Library route for recovery, processing kick, Spotlight reindex, semantic wake,
or graph wake. A non-idle/attention toolbar button deep-links to the same pane.
Semantic and graph requests publish **Waiting for capture to end** while
capture is protected and resume through the existing capture-stop
reconciliation. None of this depends on Foundation Models, so the surface is
available without Apple Intelligence.

The real-app fixture is content-free and activates only when both
`-use-temp-store` and `-seed-background-work` are present. A separate
`-enable-background-work-fixture` flag enables the real semantic and graph
supervisors against disposable storage for the recording-exclusion journey; it
does not install sample status in a production graph.

Meeting Detail now merges a seventh independently observed section for current
commitment-review reconciliation. Storage publishes only review state for
action items in the newest live summary; ApplicationKit derives transient
presentation candidates from those action items and their typed evidence.
Suggested ownership exists only for an exact linked `Speaker.personID`, and the
due-date suggestion is empty until a production extractor passes its quality
gate. The section is present in the route model so confirmation, dismiss, defer,
and evidence-seek actions can arrive without widening the core transcript or
summary observations. Meeting Detail renders the inbox as an independent,
evidence-first review section; generated candidates still cannot enter Radar or
notification scheduling until the user confirms them.

The route model does not keep seven independent observation fields. A pure
`MeetingDetailReviewAccumulator` owns the current observation token, per-section
delivery/failure accounting, last healthy values, phase derivation, and read-model
assembly. Restarting observation resets delivery accounting but deliberately
retains healthy section values; a failed replacement stream therefore degrades
instead of blanking already rendered content. The accumulator returns explicit
correction-revision and audio-directory changes, and only `MeetingDetailModel`
invalidates suggestion or playback presentation state. Optional metadata
one-shot/request identity is separately scoped in
`MeetingDetailMetadataSuggestionState`, so unrelated section delivery can fence
stale generation without coupling it to playback attempts.

Meeting Detail routing enters `MeetingDetailScene` (D223). The scene owns the
route's observable `MeetingDetailModel`, is keyed by `MeetingID`, and is the
only detail presentation
type allowed to receive `AppServices`. It projects current refine, navigation,
summary-provider, mirror, and disposable-performance values plus explicit
meeting-scoped actions into `MeetingDetailView`; the view does not create its
model or observe the process composition root. Locale and time-zone rendering
uses a pure Foundation-only `MeetingDetailPresentation` value. This shell
changes no released control or workflow and is the seam for later section
extraction.

D224 uses that seam for three focused SwiftUI sections. The header receives
formatted identity/facts, participants, inert recommendation values, and
explicit rename/accept/dismiss actions. The trust section receives durable
processing and privacy values plus retry/recovery/navigation actions; retry
progress is its only local state. The generated-document section receives one
summary snapshot, typed action items and evidence, available recipes/engines,
and explicit copy/regenerate/feedback/seek actions; tab selection is its only
local state. It shares one content-free evidence control with Apuntador, so
current/stale/unavailable proof remains adjacent to the claim and navigation
still returns through the route owner. A Foundation-only projection retains
original Markdown section ordinals and removes `Action Items`/`Pendientes`
from visual tabs only when typed action items already represent that appendix.
Legacy summaries without typed commitments retain their Markdown section.
The three section roots use accessibility containment so their stable section
identifiers do not overwrite the nested controls exposed to Voice Control,
assistive technologies, or XCUITest.

D288 adds a fourth child on the same boundary. `MeetingDetailSummaryPlaceholder`
receives the meeting's durable jobs plus one generation action and owns what a
meeting without a summary offers. When the newest `summary` job ended
`cancelled` it states why above **Generate summary** (`detail-summary-abandoned`),
distinguishing a superseded input from an unavailable engine, unless another
summary is pending or running, as when merged voices replace the job. This is the only
surface that can say so: a cancelled job is not a failure, so the meeting stays
`ready`, `lastProcessingError` stays cleared, and neither the trust section nor
the library row mentions it. `needsAttention` is deliberately not reused —
it offers recording recovery for something that was never a recording problem.
The reviewed boundary advances to 372 interaction signals, twelve owners, and 28
UI journeys.

D225 adds `MeetingTranscriptContent` as the Foundation/ApplicationKit value
between accepted transcript evidence and review presentation. The accepted
factory projects each source segment to one stable row and carries source
segment IDs, speaker, channel, per-turn spoken language, timing, confidence,
and finality. D229 adds a pure `ComposeTranscript` policy that can replace,
reassign, split, merge, suppress, or restore visible rows while retaining every
source ID. Lineage separately records raw/refined base material and the
accepted/composed projection, including a composed reading with no active edit.
Stable final base rows, exact split partitions, ordered merge/supersession
targets, and unique generated row identities fail closed before presentation.
Neither `MeetingDetailView` nor its row renderer decides which correction wins.
At the D225 boundary the app had not opted into composed rows yet; D231 later
adopted them for Meeting Detail. Chapters derive from the same snapshot as the
visible rows, preventing independent projections from drifting.

`MeetingTranscriptNavigationState` resolves generated evidence through source
IDs and timestamp-only Library/Ask/Spotlight routes through the visible-row
timeline. It keeps an exact pending seek while waveform/player construction is
still in flight. A process-owned citation request remains pending across route
or view reconstruction until the matching prepared player actually accepts the
seek; identity-checked acknowledgement cannot clear a newer request. Playback
synchronization performs a start-time upper-bound
search plus a maximum-end segment-tree lookup, retaining the released overlap
and gap behavior without scanning up to 20,000 rows every 200 ms. The extracted
transcript and chapter sections receive only immutable values and explicit seek
or rename actions. Row rendering is a stable-ID `VStack` for a transcript of at
most 200 reading items and a single stable-ID `LazyVStack` past that (D704), a
section of the meeting page's scroll rather than its own viewport (D658); the
generic focused viewport serves only live captions and keeps reader ownership
in a separately tested pure policy. Explicit seeks, layout switches, and
non-adjacent playback jumps (`rowDistance > 5`) scroll without animation so deep
jumps converge immediately, while adjacent playback follow glides smoothly.

The transcript reads as a document (D657). `MeetingTranscriptContent.readingItems`
(ApplicationKit) is built once with the content: each chapter heading sits
before the first row at or after its start, and a row opens a turn when the
voice changes (unattributed rows compare channels) or a heading precedes it.
`TranscriptSegmentsView` draws a heading as a hairline, the time code and the
title in Fraunces (`transcript-chapter-<seconds>`, a header that seeks when
audio exists); the title wraps to as many lines as it needs, and once the
speaker margin moves above the text the time follows the title, so title and
turn text share one edge (D660). A row puts its time, and on the first row of a turn the voice
dot and name (`transcript-speaker-<rowID>`, click to rename), in a 118-point
right-aligned margin; below 640 points of width (the same threshold as the
summary's gutter) the margin moves above the text. Names read in ink, you in amber ink and an unnamed voice in ink 2 with an
open dot, because voice tones are fills. The row under the playhead is
outlined on the raised surface instead of tinted, and playback no longer fades,
shrinks or blurs distant rows; the live caption viewport keeps that treatment.
When the active row opens a chapter, playback follows its heading
(`readingKey(following:)`) so the title stays in view. The page follows the
active row only while audio plays and the transcript reaches the upper half of
the page; an explicit seek, citation or turn step scrolls its row into view (a reveal counter in
`MeetingTranscriptNavigationState` makes a repeated request scroll again),
opening a meeting never scrolls past the header, and Reduce Motion drops the
animation (D658). The player's own seeks (a click or drag on the strip, a
chapter label, ±15 s, the strip's VoiceOver adjust) are explicit too, so they
reveal the playhead's row even while paused; the resume seek on open is not
(D686). Only a hidden `TranscriptActiveRowTracker` reads the playback clock,
so the rows re-render when the active row changes, not at the 5 fps cadence.
The margin's chapter list, in the Marginalia lens, stays as a second way to jump.

D226 composes the docked player through `MeetingDetailPlayerSection`. It
receives the application-prepared playback session, the cached
`MeetingPlayerStrip`, the transcript's chapters, the
progress and result of compression or trimming started from the toolbar, and
an explicit clip-export action. It imports no playback capability module, owns no model
or local state, and cannot resolve files or perform audio work itself.
`MeetingPlayerBar` retains focused transport/clip interaction plus the native
save-panel state needed to choose a clip destination. When AVFoundation fails the
item, the play button becomes a non-interactive "Can't play this audio" mark
(`player-playback-failed`). The route model and
ApplicationKit continue to own playback preparation, compression, file re-
resolution, and pending seeks.

`MeetingDetailActionSection` is the window toolbar of a meeting (D656): the
"n automations" pill (`skill-offer-menu`, hidden without offers), Re-transcribe
(`detail-refine`), Share (`detail-export-menu`: recap, exports, Gist) and More
(`detail-more-menu`: Rename… `detail-rename`, the silent-tail trim, Compress
audio (AAC) `detail-compress-audio` (with a tooltip describing the irreversible
AAC trade-off and possible speaker-separation impact on later Refine), and Move
to Recently deleted
`detail-delete`). `MeetingDetailRailSection` is the always-present margin beside the summary
and transcript, or above the transcript in one column (D658, D670): three text tabs, the
selected one in ink over a 1.5 pt rule, of which exactly one lens shows at its full height in
the page scroll. Marginalia (`detail-rail-tab-marginalia`, default) holds
processing that needs attention, the chapter list (`detail-chapters`, `chapter-<s>`) and
`MeetingDetailNotesSection` (`detail-notes-section`: My notes, Tidy up `detail-enhance-notes`,
the tidied notes, and any note without a line). Apuntador (`detail-rail-tab-apuntador`)
holds the persisted cards. People (`detail-rail-tab-people`, `MeetingDetailPeopleSection`,
`detail-people`) holds suggested names, voice matches with no visible line and the
remember-person and recognize-voice offers; its tab shows how many wait and the composition
selects it when a new suggestion or offer joins, unless processing needs attention. A lens without material shows one sentence
(`detail-rail-empty-*`). Speaker questions and interruptions live inside `MeetingVoicesTable`
(`detail-meeting-health`) rather than a duplicate rail tab. The selected lens is composition state passed in as a
value with a `selectTab` action, so the rail itself stays stateless.
`MeetingDetailActivityLine` renders the privacy receipt and the action history
as one quiet label at the end of the date line (`detail-privacy-receipt`;
ink 3 when everything stayed on this Mac, caution semibold otherwise) whose popover
(`detail-activity-popover`) carries the remote attempts, the private iCloud
disclosure and every `skill-receipt-<skillID>` row. None of these sections can reach the model,
services, store, or preferences.
`MeetingDetailScene` owns one observable `MeetingDetailFlowState`; its typed
sheet, dialog, alert, and export routes replace independent modal flags while
preserving Refine and mirror presentations owned by their source services.

D228 removes the remaining presentation monolith without introducing another
observable feature owner. `MeetingDetailView` projects one short-lived
`MeetingDetailCoordinator` from the route model, scene actions, and typed flow
state. Focused coordinator extensions translate identity and document intents
into existing model/application effects; they own no state and are never
passed to child views. The scene owns route mutation and the
`mirrorAfterMeeting` preference, exposing only explicit actions and an
immutable preference value to the child. `MeetingDetailFlowHost` owns native modal and exporter
presentation through explicit values/actions, while
`MeetingDetailNotesSection` and `MeetingDetailRefineReviewSheet` own their
focused rendering only. `MeetingDetailPlaybackNavigation` retains evidence
focus and pending seeks across transcript and player sections but receives an
already prepared session and cannot resolve audio or storage. Architecture
tests keep the root at 500 lines or fewer and reject model effects or broad
composition dependencies in presentation children.

The meeting reads as one page (D658). One vertical `ScrollView`
(`detail-page-scroll`) holds the header and Voices table, notices, and then
`MeetingDetailPageLayout`, a custom `Layout` over three sections in order:
generated material (summary, commitment inbox and notes, each at its full
height), the rail (`detail-secondary-rail`) and the
transcript (`detail-transcript-section`). When the page is wide enough for a
260–300 point margin (30% of the width) while the reading column keeps 540
points, the rail sits beside the material, its top level with the standfirst,
and the transcript spans the page under the material: its header, chapter
headings and turns keep the reading column and the margin beside them holds
margin notes (D669); otherwise all three stack in one column with the rail
between the material and the transcript, so the rail never narrows the reading
column.

Margin notes (D669): `MeetingReviewReadModel.marginNotes(in:)` keys each
decision bullet with typed evidence and each action item with evidence to the
visible row holding its first evidence line that still resolves, only while the
summary is current; dismissed and deferred commitments stay out. A row's
notes render as cards (`MeetingMarginNotesView`, `pvCard(.outlined)`) in the
margin beside the row, top-aligned with it, and a card taller than its line
makes the row taller, so cards never overlap. A transcript that holds notes
tells `MeetingDetailPageLayout` so (`MeetingTranscriptHoldsMarginNotes`, a
layout value), and on a wide page it then starts below whichever of the
material and the rail ends lower, so no card can meet the rail; the layout
computes that from the sections' heights, and no row measures its position or
keeps layout state. Each row and the transcript header go through
`MeetingTranscriptLineLayout`, which derives the reading column and margin
widths from the width it is proposed, so no measured width is written to view
state; only the speaker margin's narrow/wide switch is a geometry-derived
flag. The page scroll sits in `MeetingDetailViewportLayout`, which takes the
size it is offered without measuring the scroll, so a minimum or ideal size
query from the window never lays the lazy transcript out at a width the page
does not have; the page and line layouts answer `explicitAlignment` with nil,
cache their measured frames across `sizeThatFits` and `placeSubviews` in a single
pass, and place subviews with `height: nil` so `VStack` never re-measures lazy
content through `prioritize`. `MeetingDetailPlayerSlotLayout` likewise answers
AppKit's zero-size `minSize()` probe without measuring `MeetingPlayerBar`'s
nested `ViewThatFits`, `PlayerClock` isolates its 5 fps digits in an overlay over
a duration-sized hidden placeholder, and `MeetingPlaybackSession.synchronize()`
runs when a paused player reports a change, never on a timer, samples a playing
one every 200 ms of wall time whatever its speed, and writes observed
transport fields only on change, so toolbar and player views are not invalidated
at 5 fps while idle or playing. On a one-column page the same
cards fold under the line's text, on its edge. Because `MeetingDetailPageLayout`
no longer passes a concrete height to the transcript, a long transcript renders
all reading items in one `LazyVStack` instead of stacked lazy runs (which caused
`ScrollViewReader` deep seeks to cascade through hundreds of synchronous layout
passes into an AppKit DisplayCycle exception). A short one (at most
`TranscriptReadingLayout.eagerItemLimit`, 200 reading items) renders in a plain
`VStack`: a lazy stack estimates the rows it has not built from the few it has,
so one noted line made the page's height change each time a wheel scroll built
or dropped a row, and the page re-laid itself out without end (D704). That eager-vs.-lazy choice locks per `(meetingID, baseTranscriptRevision)`
(`TranscriptReadingLayout.ContainerModeLock`) once non-empty reading items
arrive, so hiding, splitting, or restoring lines across 200 items never swaps
`VStack` and `LazyVStack` mid-session or shifts the reader's scroll position;
switching to another meeting or replacing the transcript via Refine resets the
lock. Row identifiers and `scrollTo` targets are unchanged. A decision card (`margin-decision-<id>`) reads
"✓ Decision", the bullet in SF semibold and the Decisions tab's own
`DecisionConfirmationControl`: Confirm… (`-confirm`, the decision sheet) or
Confirmed with its topics (`-confirmed`, a menu that removes a topic);
confirmations load with each presentation refresh while any decision card
exists. A commitment card
(`margin-commitment-<id>`) reads "⚑ Commitment" or "Commitment · due <day>"
(`-caption`, amber when you own it, ink 3 otherwise), a checkbox with the item
(`-done`, the same to-do toggle as the To-dos tab), who said the line and who
owns it ("● Marta asked · ● You own it", or "● You said it and own it";
`-attribution`, from `OpenItemSource.attributing`, the rule Today's to-dos use
too: a confirmed assignee by name even when they never spoke, a proposal's
owner only when that voice is linked to a person, since confirming preloads
Unassigned otherwise (D687)) and, while it waits for review,
Confirm… (`-confirm`, the commitment confirmation sheet hosted by the transcript
section, preloading the owner the card names, after any speaker fix) and a ⋯ menu (`-more`) with Review later (`-defer-tomorrow`,
`-defer-week`) and Dismiss (`-dismiss`). That menu, the inbox's and To-dos'
Review later and Radar's Later are one `CommitmentReviewLaterMenu` over
`CommitmentReviewLater` (Tomorrow, Next week), so the choices and their
revisit dates never drift apart. The commitment inbox above the
transcript lists only pending candidates whose evidence has no visible row,
such as a hidden line (`MeetingMarginNotes.inbox`). Your notes join the same
projection without needing a summary (D670): each note keys to the row active
at its timestamp (`activeRowID(at:)`, else the first row) and reads its kind
(Note, Objective, Link, Code, File) with its text (`margin-note-<id>`). A voice named without a tap
(`MeetingMarginNotes.addingVoiceMatches`, added to the model state's margin
notes since voice matches change outside review updates) keys to that voice's
first row and reads "Named by voice", the name, Undo (`detail-voice-auto-undo-<label>`)
and Keep name (`detail-voice-auto-keep-<label>`) (`detail-voice-auto-<label>`).
The projection is rebuilt with every read-model update, beside the transcript
reading, not per render. The
page keeps 28-point side gutters, caps at 1,240 points and centres beyond
that. Transcript turn text shares the standfirst's left edge (the same 118-point
gutter and 22-point gap; the rows' outline inset is given back by the stack),
and the rail's tabs sit compact at the leading edge. The rail's lenses grow with
the page instead of scrolling on their own. The generated document keeps its
118-point gutter of kicker, counts, version and menus beside the lede from 640
points of width and moves it onto a row above the lede below that, wrapping
onto two lines before anything truncates. The docked player sits below the
page scroll across the whole detail width (main column and margin), on card
under a one-point `line` hairline, its content capped and centred like the page
column so its edges align with the text above; the scroll view ends at its top
edge, so the last transcript line always scrolls fully above it (D659). There is no
pane selection and no measured height policy: commitment cards, notes and the
first chapter all render in the flow, and a short window simply scrolls.

D231 adds the first correction adopter without reopening that composition
boundary. Meeting Detail observes correction history and asks an ApplicationKit
projection for the current-revision composed snapshot, falling back to accepted
material on malformed history. One focused editor owns text and speaker
presentation only; the application command validates history and atomically
persists independent lanes. Original evidence and append-only history remain
available, durable Undo restores each active lane, structural rows fail closed
with guidance, and every control has keyboard and accessibility reachability.
At that decision boundary, search, summaries, exports, and generated evidence
remained accepted-only. The reviewed boundary at that stage covered 371
signals across twelve owners and 27 UI journeys. D232 keeps structural policy
in ApplicationKit: the focused surface
offers only validated explicit merge neighbors, split inputs and timing, and
recoverable hide-as-noise. Hidden accepted evidence remains reachable after the
composed row disappears, and restore appends history rather than deleting it.
One immutable structural projection precomputes row contexts and hidden evidence
for each observed detail snapshot, avoiding transcript-wide work per rendered
row.

`MeetingDetailModel` derives an immutable `MeetingDetailTranscriptPresentation`
on every core delivery and whenever its chapter-title set changes. It retains
the exact existing composed reading and accepted structural projection across
unrelated summary, privacy, notes, and playback updates. A failed core read
keeps the healthy pair; a missing core clears it. Matching core and presentation
publish together on the main actor without suspension. Rendering, citation
focus, and playback seeks reuse the same current reading. Same-revision row or
refinement changes still rebuild; revision identifiers are not cache keys.
Original composition failure falls back to accepted evidence, and an unedited
composed reading still has distinct lineage. `transcriptReadings` composes that
accepted reading once for both the fallback and the structural projection. No persistent or process-global
cache is introduced.

Metadata eligibility consumes this same current reading rather than rebuilding
it. Only an actual eligibility check maps canonical current rows through the
shared ApplicationKit generation-segment mapping and extracts chapter starts;
core and chapter-title deliveries add no eager generation work. Displayed
chapter markers are not a substitute: accepted fallback or overlapping split
rows can have a different extraction order before the reading sorts its rows.
Raw/refined material, correction fallback and generation ordering remain exact;
title-only changes do not alter eligibility. Requests still use the current
review and the existing one-shot, freshness, cancellation and request-identity
rules.

D407 makes correction presentation a scene-flow invariant rather than a
transcript-viewport side effect. Activating a visible correction accessory
captures its text context, structural context, exact accepted reading, and base
revision before setting one typed sheet route. `MeetingDetailFlowHost` renders
from that immutable target and passes the same revision/reading back to the
application commands; a missing target produces an explicit unavailable sheet
instead of conditionally empty native content. The transcript section retains
only reading, seek, rename, correction-presentation, and hidden-evidence intents.
This preserves immutable evidence and fail-closed command validation while
keeping correction controls reachable in compact supported macOS windows.

D408 closes the remaining cross-version compact-window activation gap. SwiftUI
can expose a descendant clipped below a `ScrollView` as hittable even though a
synthesized click lands outside the viewport. The meeting page therefore
exposes one stable `detail-page-scroll` boundary (D658), and XCUITest reveals
correction and commitment actions until their complete frames are contained by
the exact viewport. The traversal is bounded and still requires a stable hittable frame.
Saved live objectives attach their UUID identifier and exact text label to the
containing accessibility row rather than a leaf `Text`, whose representation
varies across supported macOS versions; its toggle and removal actions remain
contained children. The real-app journey queries both that prefix and exact
label, then uses bounded viewport geometry to reveal the row; an absent
offscreen representation moves toward the row's known later-content position
in steps of at most 48 points instead of relying on a host-sized scroll delta.
Meeting Detail correction and commitment tests derive each bounded scroll
direction from the target relative to the current identified viewport. One
predicate waits for the nonempty, hittable, fully contained frame to remain
stable after a scroll; a target already inside the viewport is allowed to
settle without another wheel event, and an unresolved target fails before
activation. This existing readiness contract does not establish universal
compact-window reachability: the calibration and forced-compact fixture
experiments were withdrawn after retained real-app and native counterexamples.
The ordinary correction journey preserves its mutation assertions but does not
claim to close that separate harness limitation (see GAPS and D533).

D233 extends the route projection with derived-artifact freshness rather than
deleting immutable history. A correction clears route-local generated metadata,
renders the prior summary and Apuntador cards with localized stale guidance, and
makes their evidence nonactionable as current proof. The summary action builds
generation material from composed rows, persists evidence against accepted
source IDs, and relies on StorageKit's final lineage fence. D313/D330 serve
current replacement text through lexical and semantic lanes while structural
rows stay excluded pending a shared result identity. D331 makes Apuntador
regeneration explicit and whole-snapshot: it reuses the composed reading,
preserves stale cards on every incomplete or failed outcome, and never starts
from the correction itself. Automatic regeneration remains deliberately
absent. D234 adopts the composed reading
for explicit document export without changing that retrieval policy. One
route-local provenance option is enabled only when corrections exist, persists
while the detail route stays open, and travels through typed model effects; the
native menu remains a presentation surface, not an export-policy owner.

### Resource workload measurement (D148)

`AppServices` owns one `AppResourceWorkloadTelemetry` adapter and injects its
Core port into application workflows, transcription, live attachment,
Spotlight, sync, waveform, and Meeting Detail projection. The process-shared
intelligence scheduler receives the same port through a narrow event relay
because provider instances are created ad hoc. The adapter begins and ends one
generic `Resource workload` Points of Interest interval using only public,
allowlisted class/kind/operation/outcome enum values. Its API cannot accept
meeting IDs, transcript, speaker data, file paths, model names, error text, or
network identity; process-local span IDs remain internal and are not logged.

Recording Start and Stop are classified as recording-critical application
transactions. Live consumers remain separate from batch queue wait and
execution. Model prepare/load/release, diarization, intelligence, Spotlight
reconciliation, sync cycles, waveform derivation, first-detail projection,
audio compression/clip export, and support export are measured at their
existing async operation boundaries. `AudioCaptureKit` contains no resource
telemetry, so realtime callbacks never acquire this adapter's lock or emit a
signpost. The existing exact `Meeting Detail First Content` interval remains
in parallel for the established 5,000-segment baseline. No admission,
deferral, priority, concurrency, model-residency, or eviction behavior changes
in this measurement slice.

### Pure resource admission policy (D157)

`PortavozCore.ResourceGovernorPolicy` is a synchronous, deterministic,
Sendable policy with no platform imports or side effects. Its snapshot
combines capture state/source health, categorical memory tier and disk state,
memory and thermal pressure, resident heavyweight model families with optional
measured footprints, foreground-action presence, durable backlog, power
source, and Low Power Mode. The request combines the existing content-free
workload descriptor with either admission or durable-checkpoint evaluation.

The result separates one admission disposition from a deterministic set of
unrelated idle model families to evict. It can admit immediately, admit with
reduced concurrency, defer until capture stops, defer until host/storage/power
conditions recover, pause after a checkpoint, or reject foreground work with
an exact recovery action. Battery and Low Power Mode use distinct deferral
conditions. Active recording-critical work is always admitted; only Start
preflight can reject failed input or critical storage. Optional post-capture
and maintenance work yields to every protected capture state, while live work
continues and sheds concurrency under pressure. Model release is always
admitted because it reduces pressure rather than adding a resident capability.

The Core policy remains pure: it does not read `ProcessInfo`, inspect storage,
schedule tasks, load or release a model, or enter `AudioCaptureKit`. The
application enforces its idle-model eviction output under platform memory or
serious thermal pressure and its capture-only semantic-maintenance
admission/checkpoint output (D177). Host-pressure, power, storage, general
scheduler, and reduced-concurrency outputs remain inactive. Optional footprint
bytes and categorical memory tier are not compared against invented limits;
accepted GOV-0 evidence must define numeric budgets before broader adapters
can enforce them.

### Capture-admission ownership

The app's capture-admission mirror is independent of model residency. Only
recording phases set it: preparing is starting, recording is active, processing
is stopping, and idle, done or failed is inactive. Semantic and memory-graph
maintenance, standing briefs, sync, backup, legacy-dictation retention and model
admission read that mirror and resume when it returns to inactive. Existing
model-generation/use leases and idle-release delays are unchanged. Capture
ownership does not itself guarantee transcription completeness. The
background-work waiting status names capture rather than only a meeting
recording.

### Pure model-residency lifecycle (D158)

`PortavozCore.ResourceModelResidencyLedger` is the deterministic lifecycle
contract between resource policy and concrete model owners. For each closed
heavyweight family it records unloaded, loading, resident, or releasing state;
an exact active-use count; and optional measured footprint bytes. Load, use,
and release operations receive opaque generation-fenced tickets. A late load
completion cannot publish over a newer attempt, duplicate use completion cannot
reduce another consumer's count, and stale release completion cannot remove a
newer resident runtime.

Only an idle resident family can enter releasing. It remains in the
`ResourceGovernorSnapshot` projection until the capability owner confirms that
the concrete runtime is gone; a cancelled release restores resident state.
Records and resident projections preserve the closed family order for stable
diagnostics and tests.

The ledger performs no loading, caching, scheduling, sleeping, model download,
checksum verification, pressure observation, or runtime release. It stores no
model/provider identity, file path, prompt, or transcript content and never
enters `AudioCaptureKit`. The macOS `AppServices` composition root owns exactly
one lock-protected ledger adapter for the process, so MainActor capability
owners and the semantic runtime actor submit atomic transitions to the same
pure Core value. Live speech, Whisper, MLX, diarization, and semantic embedding
now submit complete family lifecycles. Numeric TTL and memory-budget
enforcement require accepted resource evidence rather than constants in this
contract.

#### Characterized runtime topology

The migration surface is locked by an architecture test before adapter changes:

| Family | Current owner and acquisition | Current release |
|---|---|---|
| Live speech | `AppServices+LiveSpeechModels` coalesces one verified Parakeet load; recording, durable post-capture work, onboarding, and benchmarks retain exact-engine active-use leases | The ledger rejects release while leased; AppServices confirms concrete release after the existing 600-second generation fence |
| Speaker diarization | `AppServices+DiarizationModels` coalesces one verified reusable Core ML model pair; every live/batch meeting and voice extraction creates a fresh stateful `PyannoteDiarizer` under an exact active-use lease | The ledger rejects release while any session is leased; AppServices confirms concrete model-pair release after the existing 600-second generation fence |
| Quality speech | `AppServices+WhisperModels` coalesces one runtime load and returns exact-engine active-use leases to Refine/Import | The ledger rejects release and deletion while leased; AppServices confirms concrete release after the existing 120-second generation fence |
| Language intelligence | `AppServices+MLXModels` injects one process-owned `IntelligenceKit.MLXSummaryRuntime` into every production MLX provider and returns active-use leases around exact-directory generation | The ledger rejects release and verified-file deletion while active; AppServices confirms concrete release after the existing 120-second generation fence |
| Semantic embedding | `AppSemanticEmbeddingRuntime` coalesces one Apple Latin contextual-model load; Ask and Library borrow it only for query embedding and published-vector reads; one `SemanticCorpusIndexingCoordinator` admits background-maintenance writes; one shared resolver combines installed capability, durable pending rows, and supervisor phase | One app backfill task runs at a time; product queries never download assets or write the corpus; release is explicit and rejected while leased; no evidence-free idle timer is introduced; CLI and standalone benchmark processes own isolated runtimes |

The ratchet also proves there is one process ledger construction, five fully
integrated runtime adapters, and no production semantic constructor outside
the dedicated app adapter. This is not approval of the current idle constants;
semantic embedding intentionally has no residency idle-release timer. Its
separate persisted retry or lease-expiry wake owns maintenance scheduling only.
The pressure adapter can release any idle family immediately, while delayed TTL
replacement still requires accepted evidence.

### Whisper residency adapter (D160)

`AppServices+WhisperModels` is the first concrete residency adapter. Verified
preparation remains app-scoped asset work. Runtime acquisition then coalesces
concurrent callers for the same selected descriptor behind one load task and
one `.qualitySpeech` load ticket. A current success publishes the exact
generation as resident and claims the first use lease in the same synchronous
MainActor step; failure returns only that generation to unloaded. A different
descriptor never waits in the unleased publication window: it is rejected
while the first runtime load is active.

Acquisition returns `WhisperRuntimeLease`, which binds the concrete
`WhisperEngine` to one active-use token. Refine freezes its descriptor when the
use case is composed, and both Refine and Import transcribe only through their
retained lease instead of reading mutable shared state after an await. Their
existing `scheduleIdleRelease` application hook ends that lease on success,
failure, or cancellation before arming the two-minute timer. Another caller
may join the same runtime, but a different variant cannot replace or delete it
while any lease is active.

Release is two-phase: the ledger first admits only an idle resident family,
AppServices detaches the concrete reference, and the exact ticket confirms the
unloaded state. A rejected confirmation restores the retained engine and
cancels the release transition. Model files are never deleted by runtime
release, and no download, verification sweep, timer, or wait enters an audio
callback. The balanced profile retains the 120-second delay; explicit lightweight mode
uses the same lease-protected release after a 30-second grace (D526).

### MLX residency adapter (D161)

`IntelligenceKit.MLXSummaryRuntime` replaces the hidden static cache with an
injectable actor that owns only concrete `ModelContainer` mechanics.
AppServices constructs the one production instance and every manual, Import,
and durable post-capture provider receives a narrow runtime client. The
isolated `--mlx-smoke` runner constructs its own explicit runtime because it
terminates after benchmark evidence and is not application composition.

Acquisition coalesces the same standardized verified directory behind one
`.languageIntelligence` load ticket. A current success publishes resident
state and claims the first active-use token in the same MainActor continuation.
A different directory is rejected while a load or lease is active. The client
holds that token through `respondPrepared` and ends it on success, failure, or
cancellation before arming the existing two-minute timer. The independent MLX
scheduler still owns GPU priority and single-flight inference.

Release begins only for an idle resident family, drops the concrete container,
then confirms the exact ledger ticket. Settings refuses verified model removal
during load or active generation. Runtime release never removes verified files,
and asset preparation remains outside generation and every audio callback. The
balanced 120-second delay and unknown measured footprint remain unchanged.
Explicit lightweight mode changes idle retention, not measured footprint (D526).

### Live-speech residency adapter (D162)

`AppServices+LiveSpeechModels` owns the one production Parakeet runtime and its
complete `.liveSpeech` ledger lifecycle. Same-process callers join one verified
load task. A current success publishes the runtime and claims the first use in
one synchronous MainActor continuation; every joiner receives its own
`LiveSpeechRuntimeLease`. Cancellation after a shared load finishes ends the
new token before propagating, so a cancelled waiter cannot strand active use.

Recording preparation uses a separate resident-only acquisition and therefore
never starts model work before audio. `LiveTranscriptionAttacher` receives an
opaque runtime handle whose completion ends the AppServices lease. It owns the
handle through every channel consumer and releases it only after their streams
drain. A cold load may outlive the recording waiter; Stop does not await it, and
the inactive attacher releases any later result without attaching captions.
Failed source start and cancelled preparation release a previously claimed hot
runtime as well.

Durable first-pass transcription holds the exact-engine lease for its complete
file operation. The recording resource benchmark
preloads through a short lease outside its metric window, then acquires a fresh
lease for measured batch work. Onboarding intentionally borrows both live
families and ends the Parakeet token after readiness resolves. Concrete release
is two-phase and restores the runtime if ledger confirmation fails. The
balanced 600-second deadline remains; explicit lightweight mode releases idle
weights after a 60-second grace, so the Stop-to-post-capture handoff reuses hot
weights, and it cannot drop Parakeet while any production
borrower is active. `loadEnginesIfNeeded` (onboarding and benchmark warm-up) arms
the same deadline on every outcome (D526).

The live-facing acquisition methods return `LiveTranscriptionRuntime` to
recording. That handle pairs `any TranscriptionEngine` with the
composition-owned completion; its resident-only variant cannot start a model
load before audio capture. The default route borrows the verified Parakeet
residency token and applies the benchmark observer at that boundary. An explicit
meeting preference may instead choose Apple Speech on
macOS 26 with a fixed en/es language and an installed equivalent OS asset.
The Apple route is asynchronous and therefore never claims a resident handle
before meeting capture; it hot-attaches and leaves earlier audio for durable
Parakeet recovery.
Post-capture and batch callers keep the concrete Parakeet lease. Type erasure
does not move Apple platform types into ApplicationKit or Core.
An already-cancelled borrower is rejected before the shared model-load task or
residency admission begins; cancellation after an admitted load keeps the
existing process-owned preparation semantics for later sessions.

### Diarization residency adapter (D164)

`DiarizationKit.PyannoteDiarizationRuntime` separates process-reusable Core ML
weights from the stateful `DiarizerManager` speaker database. AppServices owns
one runtime, joins concurrent verified preparation behind one
`.speakerDiarization` load ticket, and claims the first active-use token in the
same MainActor publication step. Each joiner receives a distinct
`DiarizationRuntimeLease`; cancellation after a shared load ends that token
before propagating.

No meeting reuses a `PyannoteDiarizer`. Live recording, durable post-capture
attribution, Refine, Import, local-voice enrollment, and participant-memory
extraction create fresh sessions from the retained weights and hold their
leases through inference. Identity is sampled separately for each operation,
and durable post-capture execution receives the exact sample already included
in its operation fingerprint. Saving or deleting the encrypted voiceprint does
not require dropping the model pair, cannot alter admitted durable work, and
cannot leave stale identity inside a later session. The CLI remains a separate
short-lived composition.

Release is two-phase and accepted only when every operation has ended.
AppServices detaches the reusable model pair, confirms the exact ledger
generation, and restores the retained value if confirmation fails. Verified
assets remain installed, degradable diarization still produces honest
unattributed transcript, live hints remain optional, and no model operation
enters an audio callback. The balanced profile retains the shared 600-second
deadline; explicit lightweight mode still waits for every active lease (D526).

### Semantic embedding residency adapter (D165)

`AppSemanticEmbeddingRuntime` is the process-owned actor behind
ApplicationKit's `SemanticEmbeddingRuntimeClient`. It constructs at most one
`SentenceEmbedder`, coalesces concurrent preparation, and records the complete
`.semanticEmbedding` load/use/release lifecycle through the same
`AppModelResidencyLedger` used by the MainActor model adapters. Load completion
and the first active-use acquisition are one atomic ledger operation; failure
clears the current load generation and permits a later retry.

Library, Ask, and background maintenance receive the runtime by dependency
injection; only maintenance receives the semantic-indexing coordinator.
Library and Ask share one `ResolveSemanticCorpusReadiness`, never request a
download, never join an indexing flight, and hold an active-use token only
while embedding queries and reading already-published vectors. The standalone indexing
and recording-plus-indexing resource workloads use the same app runtime but
remain isolated benchmark owners of their operation; the CLI owns one
equivalent process-local runtime and the scale-only CLI benchmark remains
isolated.

Explicit release begins only for an idle resident family, drops the retained
model, and confirms the exact release generation. It never deletes macOS
assets, waits in an audio callback, or introduces an unmeasured TTL.

### Pressure-driven residency release (D166)

`AppResourcePressureMonitor` is a process-scoped macOS bridge over
`DispatchSourceMemoryPressure` and
`ProcessInfo.thermalStateDidChangeNotification`. It stores only the latest
closed memory/thermal enums and publishes a content-free snapshot to
AppServices. Disposable `-use-temp-store` launches and isolated resource
benchmarks install no observer, preserving deterministic UI and benchmark
evidence.

`AppServices+ResourceGovernor` submits a release workload plus the real
residency projection and capture phase to the existing pure policy. It applies
only the returned stable list of idle families, routing each request back to
its concrete release owner: live speech, quality speech, diarization, MLX, or
semantic embedding. Every release retains its family-specific two-step ledger
transition and cannot detach a leased runtime or delete verified assets.

When pressure first arrives while a family is active, the ledger does not
queue a stale release ticket. Instead, ending the final exact-use lease invokes
one composition observer after the ledger lock is released. The MainActor
adapter re-reads the monitor's current state and latest residency snapshot,
then asks the pure policy again. This provides eventual release under
persistent pressure without executing async work under the lock.

The adapter changes no idle TTL, scheduler, admission/deferral behavior, model
download lifecycle, or AudioCaptureKit callback. It does not wait on capture
and carries no meeting IDs, text, paths, model names, or raw errors.

### Capture-exclusive heavy-model admission (D167)

RecordingController publishes every phase transition to AppServices, which
maps it to the closed `ResourceCaptureState` enum and stores it in one
lock-protected, content-free mirror. The mirror lets the residency ledger's
non-MainActor final-use observer decide whether reconciliation is relevant
without reading observable UI state. Starting, active, and stopping phases
request a governor pass even under nominal host pressure; inactive phases do
not.

The app submits only `.load` requests for the quality-speech and
language-intelligence families. Its memory tier remains `.unknown` until
accepted hardware evidence supports classification. On an unknown host during
protected capture, the pure policy requests release of an idle peer and defers a
second pair-member load if that peer is loading or still has an active lease.
The adapter projects a loading ledger record as non-idle governor occupancy,
without making it releasable, so concurrent cross-family acquisitions cannot
both pass. Two tasks already active before Start are never interrupted; their
final-use callbacks make each newly idle member eligible for reconciliation. The
existing constrained policy remains stricter; standard and large tiers are
unchanged. The adapter executes the pair's release/defer contract and two rules
for language models: above 4.5 GB they neither start loading nor accept a new
inference during capture (a resident model under that size asks to `.execute`, so
the pair rule does not apply), and critical host pressure refuses the first load of a
durable post-capture job (`hostPressureDeferred`, `MLXFirstLoadPressureGate`).
The summary of an import is one of those jobs. Its later passes, the transcription
of an import, naming without a queued summary and manual actions are admitted. A post-capture job held back by capture is suspended
with its attempt refunded until capture stops, while jobs of other kinds keep draining. One held back by pressure spends
its attempt: it retries after 60 seconds and then after 10 minutes, and the third
refusal fails it as `processing.host.pressure`, which moves the meeting to
`needsAttention` with **Retry processing** and still runs the post-meeting
action, once per meeting and never for an import. Other summary jobs wait for `heldUntil` (60 seconds)
without spending an attempt, and jobs of other kinds keep draining. A refused request restores the idle deadline of the model that stays
resident.

Whisper checks before verified preparation, atomically rechecks and reserves
its load ticket immediately before engine loading, and checks before publishing
the loaded engine. MLX uses the same atomic admission-and-reservation step
after any prior-runtime release and immediately before loading, then checks
before publishing residency. The repeated checks are required because either
capture or the peer runtime can start while asynchronous work is suspended.
Every rejection rolls back the exact load ticket; MLX additionally releases
the prepared container. The user receives one localized instruction to finish
the recording before starting the competing large on-device AI task.

Architecture coverage proves preparation and publication checks plus one
atomic load-admission reservation in each adapter, phase-mirror publication,
pure-policy dispatch, concrete-owner release, and the absence of model
lifecycle, model stores, Whisper, MLX, or their release methods from
`AudioCaptureKit`. Verified files stay installed; capture callbacks perform no
model download, checksum sweep, or release wait.

### Capture-prioritized semantic maintenance (D177)

AppServices builds one `DurableMaintenanceGate` from its content-free capture
mirror and the pure `ResourceGovernorPolicy`, then injects it into the
process-owned `IndexSemanticCorpus`. The gate receives only a closed workload
descriptor and admission/checkpoint phase. Its snapshot deliberately keeps
memory tier, disk, pressure, thermal, power, and model residency at their
neutral or unknown values; this first adapter enforces only the
threshold-independent protected-capture rule.

Starting, active, and stopping capture prevent a new semantic pass. Work
admitted before capture finishes its current bounded database batch and pauses
before fetching another. The operation reports policy suspension separately
from cancellation/failure and leaves every remaining embedding row `NULL`, so
the next background signal resumes from storage with no polling loop or
ephemeral retry owner. Exact Library search continues independently. Ask may
continue with lexical and already-indexed semantic evidence.

The gate is synchronous, lock-bounded, and outside `AudioCaptureKit`; capture
never waits for it. D178 wakes maintenance when capture stops; moving Ask's
drain entirely off the request path and activating host-pressure, power,
storage, lease, or heartbeat policy remain later resource-governor extensions.

### Signal-driven semantic maintenance (D178)

`AppServices` owns one `SemanticCorpusIndexingSupervisor` for the process and
routes app launch, searchable mutations, and capture returning inactive through
`requestSearchReconciliation()`. That funnel keeps Core Spotlight and semantic
maintenance aligned while preserving separate implementations. During
protected capture it still requests Spotlight reconciliation but defers the
semantic wake until the capture-state transition publishes inactive.

The supervisor serializes one complete drain and collapses every concurrent
wake into one later rerun. It never polls; D200 permits one cancellable future
wake for a persisted retry or predecessor lease expiration. Its production
adapter first uses a profile-free row-existence probe so an empty library never
touches the model runtime. For a nonempty corpus it requires already-installed
Apple assets and a valid active embedding profile before durable admission and
runtime borrowing; it cannot request an asset download. The D177 gate remains
the final admission/checkpoint authority if capture changes after wake
admission.

Temporary/UI stores and isolated resource benchmarks disable the owner. A
failed drain logs only an ordinary content-free operational message; durable
`NULL` rows survive and the next bounded retry, mutation, capture completion,
or launch retries them. Ask never joins the maintenance flight: exact FTS remains
authoritative, semantic lookup uses only already-published rows, and ordinary
runtime failure degrades to lexical evidence. The supervisor publishes a
payload-free process phase (`building`, `idle`, or `failed`) to the shared
ApplicationKit readiness resolver. Combined with installed assets, a valid
active profile, and one profile-aware durable maintenance probe, Ask and
Library observe `ready`, `partial`, `building`, `unsupported`, or `failed`
without preparing or writing anything.

The drain's selected rows retain segment, meeting, transcript-revision, and
exact-text identity across the model call. StorageKit conditionally publishes
only still-current rows (D198); a concurrent transcript mutation or deletion
is a skipped checkpoint, not a failed meeting or stale vector. The replacement
row remains pending and the existing coalesced mutation signal schedules the
next pass. Every accepted vector also publishes the D199 compatibility
fingerprint for its concrete model, dimension, pooling pipeline, and vector
schema. A profile change resets only incompatible derived rows to `NULL` before
the drain rebuilds them; exact FTS remains available throughout. The dormant
processing-job `.index` kind remains inactive because D200 owns derived
scheduling independently from meeting lifecycle.

### Durable semantic maintenance scheduling (D200)

The production adapter delegates one pass to
`ProcessSemanticCorpusMaintenance`. After the profile-free empty-library and
installed-asset checks, the use case recovers expired ownership, idempotently
admits the current profile/source operation, and claims one kind-wide lease.
The prepared runtime still forbids asset download and the D177 checkpoint gate
still protects capture between committed batches.

The operation heartbeats only while it owns the runtime pass. Capture policy
suspension returns it to pending and refunds the attempt. Ordinary failures
retry after bounded delays; `SemanticCorpusIndexingSupervisor` owns one
cancellable future wake for either that delay or a predecessor lease expiry,
with no polling loop. A mutation or explicit app signal cancels the stale wake
and drains immediately. After process death, launch either recovers an expired
lease or waits once until it can do so, then resumes from remaining `NULL`
vectors. Exact FTS, already-published compatible vectors, and meeting lifecycle
remain available throughout; `.index` is not activated in `processingJob`.

### Semantic search preparation in Settings (D332)

The Intelligence pane presents one explicit semantic-search status and prepare
action. `AppServices.semanticSearchPreparation` is a lazy process-scoped
observable owner, so closing Settings or opening another Settings scene cannot
start a competing request or lose the terminal state. Its client first routes
the semantic model family through `admitModelRuntimeLoad`; protected capture
therefore produces a retryable finish-recording state instead of loading a
competing model. Ordinary asset failure is also retryable, unsupported models
are terminal for the current host, and cancellation refreshes the read-only
state rather than inventing success.

Each availability inspection captures a generation before suspension. Only the
latest non-cancelled inspection may publish, and starting explicit preparation
invalidates outstanding reads. A late missing-assets result therefore cannot
replace the preparing or ready state and reopen the download action. Inspection
requested during preparation remains a no-op; no extra task or polling loop is
introduced.

Only a successful explicit request kicks `SemanticCorpusIndexingSupervisor`.
The Settings task does not scan or write the library, and the supervisor stays
disabled for temporary stores. UI automation substitutes a two-dimensional
model only when both `-use-temp-store` and
`-simulate-semantic-assets-missing` are present; the real control changes its
state from missing to ready without requesting host assets. Stable identifiers
cover the prepare button and every status. The bilingual journey asserts the
real Settings window, explicit click, ready transition, and disappearance of
the redundant action, including after leaving and reentering the pane.

The copy states that macOS manages the assets, that storage can be a few
hundred MB based on the bounded Tahoe observation, that corpus updates continue
in the background, and that exact search remains available through every
state. It does not present the measured host cache as a universal download
size or conflate installed assets with complete corpus readiness.

### Signal-driven Meeting Memory Graph projection (D273)

The composition root owns a second derived-maintenance supervisor for the
disposable typed Meeting Memory Graph. It reuses the same generic signal
coalescing, durable lease, retry wake, and capture-state boundary as semantic
maintenance, but it has an independent `meeting-memory-graph` job kind and
borrows no embedding or language-model runtime. Temporary-store automation
disables the owner.

Launch/search reconciliation, post-capture publication, explicit Meeting
Detail topology changes, and capture returning inactive wake the projector.
Mutation triggers persist the
bounded cursor even when capture prevents execution; no view owns maintenance
and no task polls SQLite. A burst while one drain runs schedules at most one
coalesced rerun, and the supervisor reports completion only after that rerun is
fully drained.

`ProcessMeetingMemoryGraphMaintenance` recovers expired leases, admits the
current profile/source generation, claims one kind-wide owner, heartbeats the
run, and delegates bounded transactions to `ProjectMeetingMemoryGraph`. The
heartbeat stops only on cancellation or lease loss; a transient store error is
retried at the next beat.
Capture or governor pressure suspends only between committed batches and
refunds the attempt. Relaunch resumes the remaining cursor. The app does not
yet read this projection for Ask, Meeting Detail, Insights, or Library; GRAPH-4
must add a bounded evidence-preserving read boundary before any presentation
can depend on it.


### Capture-safe existing-library sync admission (D179)

The existing Settings action persists the user's account-scoped request before
doing library work. `CloudMeetingSyncCoordinator` then admits UUID-ordered
StorageKit batches through the same capture-derived
`DurableMaintenanceGate`. A protected capture blocks the first database read;
capture beginning during the pass lets the current transaction finish and
pauses before the next batch or transport construction.

IntegrationsKit persists the last committed meeting identity and a separate
prepared marker in its owner-only state. The meeting batch commits first; a
crash before cursor publication safely replays that batch without incrementing
an already-pending generation. AppServices sends one content-free resume signal
when capture returns inactive, and `MeetingSyncModel` wakes only for an enabled,
explicitly requested seed. Relaunch and ordinary sync requests use the same
durable cursor. There is no timer, polling task, in-memory retry queue, or new
meeting-database schema. Ordinary future-change CloudKit delivery remains
outside this initial-seed-only gate.

### Capture-safe staged whole-library backup (D180–D189)

After the user chooses a destination, the whole-library Markdown backup enters
the shared maintenance gate as a media-export workload. Admission happens
before destination inspection or source staging. StorageKit copies one
coherent SQLite stage through bounded page groups and abandons a partial copy
when protected capture arrives. Protected capture returns a typed suspended
outcome rather than an error.

`LibraryMarkdownBackupModel` retains the process-scoped destination and keeps
the request in its preparing state while suspended. AppServices sends the same
content-free capture-inactive signal used by other maintenance owners, and the
model automatically retries the retained request after Stop. One pending bit
remembers a capture-stop signal that races with admission, while actor
serialization prevents duplicate exports.

`ExportLibraryMarkdownBackup` is one process-owned actor. After staging, it
loads one aggregate at a time and checkpoints before the next staged read,
after loading one aggregate, after rendering one document, and after atomic
publication. Its active run retains the immutable stage cursor, filename
allocator, typed results, and at most one pending aggregate or document,
synchronized via `defer` on cancellation or mid-run errors (while never
resurrecting a terminated run), with internal invariant checks throwing
`LibraryMarkdownBackupError.libraryUnavailable` instead of trapping, and
destination-directory filename refreshes on `.nameCollision` so pre-existing
collisions skip in memory rather than reserving a journal entry each.
Resume therefore continues from the same database moment and never republishes
a completed file.

A newly prepared stage is removed on completion or ordinary process-local
failure. Each current-format stage holds an exclusive kernel lease. An adopted
stage can instead abandon only its lease after recovery setup failure, leaving
the immutable source available for a later exact attempt. Process launch
performs one utility-priority scan serialized with stage creation by a root
lock, but only after cataloging every canonical recovery-operation UUID. The
scan preserves all matching stages and removes only an unprotected stage whose
owner lease can be acquired. Active work from another app instance and
lockless or malformed legacy directories remain untouched; disposable test
composition never scans the host root.

After staging and the final capture checkpoint, the application destination
adapter creates opaque Foundation bookmark identity and acquires one bounded
lease. Every execution interval resolves the bookmark, performs destination
inspection/publication through that URL, refreshes stale identity, and closes
the lease before returning. Resume reacquires identity without asking the user
for the folder. Portavoz currently uses a regular bookmark with
`withoutImplicitSecurityScope`: the hardened-runtime app is not sandboxed, so
there is no security-scope resource to hold or balance. The port and lease are
ready for a future sandbox adapter without changing the workflow.

The app also owns one versioned recovery journal per stage under
`Application Support/Portavoz/LibraryMarkdownBackupRecovery`. The owner-only,
backup-excluded operation directory persists regular bookmark bytes, immutable
completed publication records, and at most one exact pending
filename/SHA-256/byte-count
reservation; it never stores transcript, summary, or rendered Markdown bytes.
Each destination name is reserved before the atomic move and marked complete
afterward. If the post-move save fails, the actor retains the advanced
process-local run before reporting failure, so retry in the same process cannot
publish the document again.

Same-process retry persists a refreshed bookmark before adopting it, completes
or clears the exact pending reservation before advancing, and retains explicit
terminal intent when journal removal fails. Terminal retry removes the journal
before closing the staged SQLite source and does not reacquire the destination.

Metadata and pending records are atomically replaced as format-v1 JSON; the
pending record becomes one immutable, sequence-named completed record through
a same-directory atomic move. Steady-state journal I/O is therefore O(1) per
meeting instead of rewriting a growing manifest. Loading or removing a
symlink, malformed/oversized record, noncontiguous sequence, mismatched
operation UUID, or unknown version fails closed. Launch cleanup removes a
journal only when
StorageKit returns that exact UUID after proving its stage abandoned; active
and unknown work remain untouched. Disposable test composition receives a
unique recovery root.

Each new pending publication also carries its exact source cursor when durable
advancement is still safe. The recovery adapter validates that the cursor row
identity matches the reserved meeting. Cursor-less format-v1 publications
remain readable for compatibility but cannot be adopted as successful work.

After each immutable completion, ApplicationKit persists the staged source's
content-free keyset cursor in optional format-versioned metadata. The cursor mutation
is rejected while a reservation is pending, accepts an equal retry, and rejects
malformed or backward positions. A failed post-completion checkpoint is retried
before any next source read without moving the destination file again. Each
source, render, or publication failure is written as an immutable bounded
record with its exact cursor before that cursor advances. The released partial
result can therefore be reconstructed without freezing later healthy work.
Failure-record retry is idempotent, and checkpoint retry does not rerender or
duplicate the failed outcome. Rendered Markdown remains absent from recovery:
before reservation, the cursor stays behind the row so adoption can rerender it.

`ReconcileBackupPublication` narrows the remaining atomic-move crash window
without entering SwiftUI or launch orchestration. It reacquires and refreshes
the bounded destination lease, then inspects only the exact reserved final name.
The macOS adapter opens the destination directory and final component without
following symlinks or blocking on a special file, requires a regular file and
exact byte count, and streams SHA-256 while checking cancellation between
bounded reads. Missing bytes clear the reservation so the source row can retry.
Matching bytes with a bound cursor complete and checkpoint the
publication. Conflicting bytes and every matching cursor-less reservation
remain blocked; this includes old journals created before durable failure
outcomes. A checkpoint-only retry uses the furthest
immutable publication or failure evidence and does not reacquire, rehash,
rerender, or republish the destination.

`RecoverLibraryMarkdownBackup` runs once from app launch. It catalogs journal
UUIDs before stage cleanup, preserving even a matching canonical stage whose
journal child is a symlink or malformed. Zero journals performs ordinary
unprotected-stage cleanup. More than one journal is ambiguous and blocks
without adopting or deleting any candidate. One journal enters the shared
maintenance gate before destination access, reconciles pending publication and
checkpoint evidence, then adopts only the exact stage UUID and durable cursor.

Recovered state must have contiguous immutable publication/failure sequences,
cursor-bound publications, unique filenames and source positions, no pending
reservation, and a checkpoint equal to its furthest durable outcome. Active
outcomes cannot exceed the immutable stage total; completed outcomes must equal
it. The exporter rebuilds filename allocation from both current destination
names and durable completed names, reconstructs typed results, and continues
strictly after the adopted cursor. A completed operation reconstructs its final
result without destination access, removes the journal, and then closes the
stage. Missing, malformed, conflicting, cursor-less, unavailable, or ambiguous
evidence stays untouched and blocks a second backup. Capture suspension retains
the unresolved operation and retries through the existing capture-stop signal;
destination setup failure releases the adopted lease without deleting its
source. A terminal recovered-source failure clears launch ownership only after
its journal and stage are gone; a later maintenance signal cannot start a fresh
backup from the remembered destination. No launch path adds a timer, polling
task, PID heuristic, or meeting content to recovery state.

### Explicit recording process activity (D489)

`RecordingController` owns one `RecordingProcessActivity` on the main actor.
Every phase transition updates it before notifying the resource governor.
Preparing, recording and Stop processing share one Foundation activity token;
idle, done and failed release it exactly once. Retry acquires a fresh token,
and isolated deinitialization releases any remaining token without transferring
non-Sendable Foundation state between executors.

The activity uses `userInitiatedAllowingIdleSystemSleep` and a fixed,
content-free reason. It tells macOS that recording and final persistence are
user-requested work rather than relying on window visibility or audio-device
heuristics to avoid App Nap. It does not prevent display or idle system sleep,
request latency-critical scheduling, change model compute units, or keep idle
maintenance artificially active. Normal and isolated benchmark composition use
the same controller; there is no benchmark-only activity override.

Behavioral tests cover all phases, repeated sessions, failure/retry, exact token
identity, native adapter use and deallocation. They verify lifecycle ownership,
not OS scheduling, physical sleep/wake safety or a promised latency improvement.

### Live voice turns (D673)

`RecordingController.liveVoices` (`RecordingLiveVoicesModel`) holds the
recording's live voices for the stage views. Each refresh rebuilds
`LiveVoiceStage` from the full caption list, the `LiveSpeakerLabeler` labels,
the diarizer's newest turn (which names the still-open remote row), the
microphone-speech flag, your notes and the Apuntador cards:

- Voices are keyed `you` (microphone rows and remote rows the voiceprint
  labelled `Me`), the live label (`S1`, `S2`…), or `remote` for remote speech
  no window has labelled yet. `LiveVoiceStage.key(for:labels:)` is the one
  rule; the live paragraph projector and the transcript's voice chips map from
  it too. Each voice carries its turns (runs of its rows that no other voice
  starts inside, except a user backchannel of at most 1.5 s enclosed by or
  within 0.6 s of the remote run; the same `VoiceTurnRuns` rule as the
  finished Voices table),
  talk seconds (overlapping rows of one voice count once) and last-heard time,
  first heard first. Because the build is pure, relabel churn (splits with
  fresh row IDs, swapped labels, labels withdrawn) always yields the voices
  and turns of a fresh build.
- The current speaker is you while `MicrophoneSpeechGate` (in the level
  buffer: about -40 dBFS, 0.2 s to enter, 1.2 s of quiet to leave) says the
  microphone carries speech and Portavoz is not muted. A microphone sample
  counts only when it is louder than the recent incoming peak, so loudspeaker
  bleed stays out, and the gate closes after 1.2 s of incoming audio with no
  microphone samples, or when the microphone stream fails. Otherwise it is the
  open row's voice while it was heard within the last 3 s; otherwise nobody. A
  trailing refresh clears the open row's speaker, you included, after that window.
- `LiveVoiceColumns` keeps one column per second. Voice indexes are assigned on
  first sight and never move, so an update rebins only from the first second
  whose attribution changed (a growing row rebins from its own start; time
  alone only appends columns). Columns reach the last refresh, not the clock:
  the live strip draws the rest up to the elapsed time as silence.
  `strip(cast:)` hands them to `VoiceStrip`, which resamples to its width. Live voices are unnamed, so every voice but you is grey.
- Ticks: each note (`ContextItem.kind == .note`, not objectives) at its
  timestamp, and each Apuntador card at `askedAt` with the voice of its
  question row when the card's evidence names one.

A remote row that closes is relabelled at once (after Apuntador detection has
read it), so a row whose diarizer turn already arrived does not read as
unlabelled until the next window.

Requests coalesce into one refresh, at least a second after the previous one.
Nothing live runs past the clock: rows are cut at `now` (a row that starts
after it is not heard yet) and the columns span exactly `now`, so every
consumer reads the same present (D675).
The controller asks from `didSet` on the captions, live labels, live turns,
notes and Apuntador cards, so every caption delta asks, but a burst is one
rebuild. Start, Stop and the
hand-off to the next session reset the model; after Stop the durable
diarization pass re-attributes the meeting and nothing live is persisted.

### Recording stage (D674, D675)

`RecordingView` lays the live recording out top to bottom:

- `RecordingToolbar`: "● RECORDING" in the colour of the present, then the
  translation menu (its "Translate" label kept for VoiceOver only), Catch me
  up and More as a glyph. Under the width the labels need, Catch me up drops
  to its glyph too. The kicker dot blinks in a timeline hosted
  in an overlay of a fixed 8 pt frame, so the row never re-measures.
- `RecordingStageHero`: the elapsed time as minutes in ink and dimmer seconds
  (ink 3) in Fraunces with equal digit cells, the meeting title
  (`MeetingRowTitle.page`, so a default title drops its date and time),
  "Meet · started 2:26 PM · 12 voices so far" (`RecordingStageDetail`; the
  app appears only when capture taps meeting apps directly, and unlabelled
  remote speech is not counted), and Stop (⌘.,
  `recording-stop`). The width picks the scale: 112 pt clock and 30 pt title
  from 840 pt, 88/26 from 680 pt, 64/22 below. The clock ticks in an overlay of
  a hidden zero-digit placeholder (`recording-elapsed-time`).
- The status strip and input status, unchanged.
- `RecordingLiveVoicesTable` (`recording-voices`), hidden until the first
  voice is heard. `LiveVoiceTable` takes the live cast: you and the five most recent
  voices in rows, the current speaker first on a raised card with level bars
  and "speaking now · 0:20" (the time since its latest turn began, or just
  "speaking now" when that turn is more than four seconds old), the others with
  "12 s ago", "2 min ago" or "1 h ago", a share bar scaled to the widest share
  on screen, and the share. Past six, "Others · n" (`recording-voices-others`)
  shows the first three folded labels, their combined share, and opens to their
  rows by talk share, scrolling past six. Live voices are unnamed: you are
  amber, every other voice grey with an open dot and its live label (S3); an
  unlabelled remote row reads
  "Others", in the table and the caption pills alike (`LiveVoiceName`). Each
  row (`recording-voice-<key>`) reads "S1, 22 s ago, 15%". The rows rebuild
  when the live voices refresh and on one shared one-second tick for their
  recency, inside fixed-width columns, so neither moves the table.
- From `RecordingStageLayout.isSideBySide` (room for a 400 pt table, a 40 pt
  gap and the 322 pt panel), the table and `RecordingAssistPanel` share a row;
  the panel takes 34% of it (never under 322 pt, the board's proportion) and
  the row's height is the table's or the panel's 300 pt floor, and the panel
  is clipped to it; the strip and the
  captions take the full width under it and the captions take the rest of the
  height. Narrower, the table and the strip stack above the captions and the
  assist area, split as before (D504); the assist floor is 212 pt, which holds
  the tabs, the focus card, a usable list and the note field. When the split
  cannot pay both floors, the captions give way to one clear line (76 pt: the
  42 pt top fade plus a caption row) before the assist floor does; shorter
  still, the captions keep their proportional share of both floors (D681).
- The stage's height decides how much of the table shows
  (`RecordingStageLayout.voices`), so a short window (a 1024 x 768 display
  leaves the stage about 400 pt) folds voices instead of squeezing what is
  under them. `LiveVoiceTable.folding(to:)` moves the oldest rows into
  "Others" until the strip and the captions' floor fit (and, stacked, the
  assist floor). Beside the panel the table keeps at least three rows, and the
  shared row's 300 pt floor drops to what is left; stacked, a stage too short
  for one row and its fold shows only the leading voice
  (`LiveVoiceTable.leading`), with no caption or "Others" row, even when only
  two voices were heard. The open "Others" list shows as many rows as the table keeps.
  Each tab's content gives way and is clipped before the tab bar or the note
  field; the Apuntador and Objectives scroll areas are
  `recording-apuntador-scroll` and `recording-objectives-scroll`.
- `RecordingLiveStrip` (`recording-strip`): a 72 pt block. The voice
  columns (`LiveVoiceStage.strip(cast:)`, one per second up to the last
  refresh) fill `VoiceStrip(size: .live, span:)` from the left over a 16 pt
  track; the rest of the track is the time still to come. A red now line
  (2.4 pt) and "now" (`recording-strip-now`) mark the clock; above the track,
  your notes (amber line, pencil, "your note · 04:40") and Apuntador questions
  (green line, bubble, "S2 asked you · 11:20", or "Asked you · 11:20" before
  a label) are ticks (`recording-strip-tick-<id>`). Below, a ruler with a
  minor mark per minute and labelled majors every 5 minutes; the horizon is
  the elapsed time rounded up to the next major (12:04 → 15:00), and majors
  step to 10, 15, 30 and 60 minutes, then double, to stay 70 pt apart. Times
  past an hour read as minutes ("65:00"). "now" is placed first and always
  shows; tick labels go newest first, right of their line or else left,
  4 pt apart, and hide (keeping their line) when neither side is free
  (`RecordingLiveStripLayout`). A one-second timeline moves the now edge;
  label widths are measured with AppKit only when the stage changes.
- The captions (`recording-live-transcript`): a right-aligned 76 pt margin with
  the voice dot and name (you in amber ink, live labels in ink 2, unlabelled
  remote speech in ink 3) over the start time, then the words at 16.5 pt; the
  newest line is 21 pt medium. While following, the words of each line above
  the newest dim by distance down to 0.6 opacity (`TranscriptFocusVisualPolicy`
  through `liveCaptionFade()`, fed the focus line by `FocusedTranscriptView`),
  which keeps ink at 4.5:1 in light and dark; the margin keeps full ink because
  its ink 2 and ink 3 type would not. Browsing history shows every line at
  full ink. Only opacity changes, so Reduce Motion changes nothing. Translations
  stay under their line.
- `RecordingAssistPanel`: three text tabs, Apuntador (default), Objectives and
  "Notes · n" (`recording-assist-tab-companion|objectives|notes`), and the
  Apuntador state chip (`recording-apuntador-state`): one word (Listening,
  Questions only, Off, Unavailable) that opens a menu with the action that
  changes it (`recording-apuntador-turn-on|turn-off|settings`); when the
  tabs leave it no room (a 322 pt panel with a badge), the chip is a dot in
  the same tint with the word in its tooltip and accessibility label. Under the tabs
  the focus slot; a directed card reads "S2 asked you · 11:20" (the asker from
  the live tick for that card), the question quoted in Fraunces italic and the
  answer after a green "Portavoz:". Objectives holds the objective field and
  checklist; Notes lists your notes newest first, then the running summary
  (`recording-live-summary`). Under every tab, `RecordingNoteField`
  (`recording-note-field`) shows "Note at 12:04…" from its own one-second
  timeline while empty; Return or `recording-note-add` adds the note at the
  current time.
- `RecordingStageFooter`: "Talk balance" with your share of the last five
  minutes as a bar and "you 20% · listening 80%" (`recording-talk-balance`),
  then the mute control and the microphone level on a 48 pt track, then the
  capture facts:
  the input's name (`recording-footer-input`), "call-safe capture on"
  (`recording-footer-call-safe`, with the Settings policy as its tooltip) and
  the language (`recording-footer-language`): the pinned language by its own
  name, "English, auto" once auto-detect hears one language in the last 24
  final rows, otherwise "Auto-detect" (D690). The call-safe flag comes from
  the microphone source the capture built; the name is the device its engine
  has open, reported by the session after start and after every restart. The language is sampled per
  new row (every third after six), never per token. Narrow, call-safe capture
  drops first, then the language, then the name, chosen from AppKit text
  metrics against the talk balance at its 60 pt minimum bar; the bar gives
  the rest of its width before any fact drops.

`RecordingStageArrangement`, a `Layout` over `RecordingStageLayout.frames`,
places the voices, strip, captions, the stacked divider and the panel at
either width, so a resize past the side-by-side threshold keeps the panel's
cards, the note field's focus and the captions' scroll (D690).

While recording, the window's drawn title is removed; the kicker names the screen and the
Window menu keeps "Recording". While a recording is live the sidebar's red
`library-return-to-recording` button shows the elapsed time and takes the
whole row; the Import ▾ menu returns after Stop (audio can still be dropped on
the window). The disposable-store `-simulate-live-voices` fixture plays a call
twelve minutes in with you and eleven remote voices through the live labeler.

### Bounded recording-level relay (D168)

The StartRecording callback contract carries compact
`PersistedAudioLevel` values measured only after the writer accepts each audio
chunk. `RecordingController` submits them to one recording-scoped,
lock-protected relay. Submission is synchronous O(1), retains one newest
snapshot, and schedules at most one MainActor delivery per 50 ms display
window. The controller never scans PCM to update its meter.

Every compact sample still updates the established voiced-microphone and
system-channel diagnostic EMAs before presentation is coalesced, so the
low-input and missing-remote-audio thresholds see the complete stream.
A constant-space ceiling detector consumes the same values and measures
accepted audio duration rather than callback count. After sustained
system-channel ceiling exposure, the controller publishes a dismissible
transcript-quality warning. Clean audio clears the underlying state with
hysteresis. The control only dismisses presentation; it does not attenuate
audio, alter capture, or mark transcript rows as invalid.
Reset, failed Start, and Stop cancel the relay; a generation fence rejects
scheduled and late callbacks from that session. Only obsolete visual states
are latest-value-wins. Audio writing, live-transcription feeds, capture-health
events, and final transcript evidence retain their existing durability and
overflow contracts.

### Bounded translation wake relay (D169)

`RecordingController` owns one content-free `LiveTranslationWakeHub` for the
recording. Caption/coalescing changes, live-speaker relabeling, target and
source transitions, download consent, and unsupported-passthrough updates
broadcast to the currently active Translation framework lane. Subscribers
retain at most one invalidation and recompute from observable controller state;
they do not enqueue transcript rows. Canceling a lane finishes and unregisters
its stream.

Idle, download-gated, and unsupported lanes await the wake stream instead of
scheduling a permanent MainActor poll. The live routing policy examines the
newest 60 rows and sends at most eight chronological rows per framework call.
Successful calls drain the next bounded batch immediately, while actual
preparation and execution errors retain bounded retry backoff. Pair fencing and
source-revision checks reject obsolete responses; an answer dropped because the
open caption grew or disappeared is settled, not a failure, so it never shows
the paused-after-an-error state or starts the backoff. Every controller mutation
also rejects a cancelled caller, including a late framework callback after
same-pair reselection. Preparation failure revokes consent only from an active
caller for the current pair; a cancelled task cannot clear a newer approval.
Provider and response-stream boundaries stop cancelled work without publishing
an execution failure. Durable captions, audio,
Stop, and Refine never depend on this optional presentation relay.

### Recording-scoped Apuntador coordinator (D170)

`RecordingController` owns one `LiveCompanionWorkCoordinator` beside its
silence-endpoint task. Accepted turns no longer create independent wrapper
tasks. The coordinator starts one complete generation and retains at most one
newest pending request while it runs. When the active generation completes, it
publishes only if the worker remains uncancelled, then starts the retained
candidate. The result receiver still applies the existing meeting/phase fence.

Turning Apuntador off, preparing a new recording, advancing from a completed
session, and Stop all call the same coordinator cancellation path. Cancellation
clears pending work immediately and fences the active result. If a provider
does not unwind synchronously, a request from the next lifecycle waits behind
it rather than creating concurrent model work. The coordinator owns no Store
state, carries no durable queue, and never blocks capture or Stop.

D431 changes the operation injected into that existing owner, not the owner's
bound. `RecordingController` always composes
`ProviderNeutralProvenanceCompanion`; the mandatory bundled classifier admits
questions with or without Apple Intelligence, while the app-owned Foundation
Models capability enables only the optional challenger. This same injection
makes the temporary-store `-simulate-no-apple-intelligence` path disable the
challenger instead of accidentally exercising installed host assets.
The real-app fixture adds `-simulate-live-apuntador`, emits one frozen localized
remote question through the normal caption callback, and relies on the actual
compiled classifier. The fixture never supplies a card or a classification.
Settings presents `settings-apuntador-enabled` without Apple Intelligence,
distinguishes ready offline detection from Apple Intelligence answer
enhancement, and never implies that the separate post-meeting refresh lost its
Apple Intelligence requirement.

### Recording-scoped proactive assistance (D390)

`RecordingController` owns one `RecordingProactiveAssistModel` independently of
the Foundation Models Companion coordinator. The control is off at each
recording start. Enabling it evaluates the currently finalized caption window
and open objectives synchronously; each later closed-row signal and objective
mutation reevaluates the same pure policy. There is no timer, asynchronous task,
provider, network callback, or Store observation to retain the recording.

Pause preserves current cards and stops admission. Resume may admit only a
newly due signal. Disabling clears visible cards but deliberately keeps the
recording's emitted-signal set, so toggling cannot replay the same evidence.
Start reset, Stop, and the next-session transition clear all state. Completing
or removing an objective retracts its card immediately, including while paused.
At most three cards remain visible; each card exposes the exact bounded caption
range and can only be dismissed.

The recording toolbar's More panel exposes `recording-proactive-assist`;
`recording-proactive-pause` lives in the proactive panel header beside
`recording-proactive-status` so toggling proactive help never shifts toolbar
controls. The panel, status, suggestion, dismiss, and source
rows use stable `recording-proactive-*` identifiers. Copy states explicitly
that only open objectives and measured talk balance are watched and that no
model, Web request, or automatic action occurs. The system controls remain
keyboard- and assistive-technology reachable; physical VoiceOver, Voice
Control, and Full Keyboard Access evidence remains an external release gate.

### Recording-scoped live-summary coordinator (D171/D433)

`RecordingController` owns one `LiveSummaryWorkCoordinator` for deterministic
rolling intelligence plus optional selected-provider refinement. Initial recording state, each newly
closed caption row, late live-speaker relabeling, and note additions/removals
request a refresh. Requests carry no content and collapse into one pending bit.
The coordinator waits for the 40-second minimum cadence, allows one complete
cycle, and retains one later invalidation or successful backlog signal.

`LiveSummaryWindowPolicy` selects the oldest unseen closed rows, capped at 32
rows and 6,000 characters. One oversized head row still advances alone.
`DeterministicLiveSummary` merges them with at most 24 retained exact extracts
and 6,000 characters. Same-ID revisions replace prior text; note-only changes
rerender the current checkpoint and preserve its language. The controller
checks task cancellation, recording phase, and meeting identity before
publishing the checkpoint, row cursor, and visible summary atomically.

The explicitly selected Apple Foundation Models, loopback Ollama, or verified
embedded MLX engine may then refine the checkpoint. App composition owns those
adapters; UI temporary stores skip real model work by default. A content-free
source revision fences late results, and only `admitNow` from the resource
governor permits optional live inference. The same 12-second application
timeout fences every provider. Pressure, reduced concurrency, unavailability,
timeout, failure, or cancellation preserves deterministic progress and waits
for another input signal rather than polling or replaying old rows.

Preparing another recording, advancing from a completed session, and Stop all
cancel the same coordinator. A fresh request that arrives while a cancelled
provider unwinds waits for that worker to exit, preserving the one-active
invariant. The coordinator never owns durable work, and final summary
generation remains in the post-capture application workflow.

Recording Start is also the single authorization boundary for meeting capture.
Its explicit user action asks `MicrophonePermissionClient` to resolve an
undetermined microphone grant before `MicrophoneSource` exists. Existing
authorization proceeds without another prompt; denied or restricted access
returns the localized typed preparation failure without entering Core Audio.
The legacy direct physical recording benchmark performs the same preflight.
The candidate resource matrix deliberately does not: its exact disposable
admission selects the public synthetic runtime described below and constructs
no physical capture source. Therefore it proves the product recording
lifecycle without claiming microphone/system TCC, device-route, or acoustic
behavior.

The tracked `docs/evidence/resource-baseline-matrix.json` contract and
`scripts/resource_baseline.mjs` sit outside the executable. They require three
stable Release runs for every combination of 8 GB, 16 GB, and reference-memory
profiles with idle, recording, Stop, Refine, summary, Ask, indexing,
recording-plus-indexing, and recording-plus-batch scenarios. Receipts accept
only aggregate process resource metrics and bounded summaries of the same
closed workload enums. Schema 4 marks a wall or CPU distribution unstable only
when p95/p50 is above 1.25 and p95 minus p50 is at least 100 milliseconds; a
zero median blocks only when p95 reaches that floor. The contract cannot raise
the absolute floor, and raw aggregates remain visible without clipping. The
evaluator rejects extra/content-bearing fields, unknown enums, non-finite
values, duplicate JSON keys/runs/profiles, wrong memory tiers, and build
mismatches. Missing, incomplete, or unstable hardware evidence still produces
all 27 rows as a blocking owner-only scorecard. The app never reads this
contract or scorecard, and matrix completion does not enable resource
admission, deferral, residency, or eviction behavior.

The hidden Release resource benchmarks install an observer on
`AppResourceWorkloadTelemetry` only while evidence is being captured.
`ResourceRunProbe` combines those closed events with native process counters
(`proc_pid_rusage`), current volume capacity, thermal/low-power state, and
IOKit power source. It exports exact-shaped owner-only samples without content,
paths, model names, span IDs, or raw errors. The Stop probe is armed first and
atomically replays active spans before recording metrics freeze. Boundary spans
may finish into the recording sample while Stop measures them independently;
new spans enter only the Stop probe. Counter failure, changed power source,
incomplete lifecycle, Stop beyond 30 seconds, or an existing output blocks the
run. A reusable single-scenario probe owns the same observer/sample lifecycle
for Refine and later model-heavy scenarios.

`make resource-baseline` builds the exact Release bundle once, clones and
re-signs a scratch app with the separate
`app.portavoz.mac.resource-bench` identity, and runs at least three
idle/recording/Stop/Refine/Summary/Ask/indexing/recording-plus-indexing
and recording-plus-batch samples. The original
`make resource-recording-baseline` target delegates to this canonical command.
A minimal process-owning launch probe runs first and writes one fixed,
owner-only, non-replacing marker before `AppServices` exists. This is required
because LaunchServices can return success even when dyld aborts the app before
the benchmark writes its normal log or fragments. Ad-hoc candidate collection
keeps the hardened runtime but gives only this disposable scratch identity the
library-validation exception needed for its separately ad-hoc-signed embedded
Sparkle framework. Real Developer-ID resource evidence and every ordinary or
distribution app retain library validation.
A recording resource process is admitted only by one each of
`-use-temp-store`, `--bench-record`, `--bench-resource-output`, and
`--bench-resource-synthetic-capture`. It emits the fixed
`public-synthetic-dual-channel-v2` signal as 1,600-frame microphone/system
chunks at 16 kHz. The signal crosses the production `RecordingSession`, CAF
writers, live-transcription feeds, Stop workflow, and concurrent indexing or
batch scheduler while avoiding AVAudioEngine, process taps, TCC, and user
audio. Its duration-derived frame plan is exact per channel: the detached
producer stays real-time, and Stop emits only a bounded missing tail after
cancelling that producer, before it closes the stream. Repeated samples thus
drain identical PCM even when task scheduling misses the last 100 ms tick. The
benchmark session converts a frame-count mismatch into a failed capture, and
the outer runner accepts no sample unless durable Stop reaches `.done`. The
schema-4 host receipt records this input identity; physical capture remains a
separate field gate.

Every invocation also carries a 60–7,200-second in-app watchdog armed before
app composition. The shell requires its value to exceed both the configured
model timeout and the longest idle-plus-recording phase by 420 seconds, then
adds a 30-second outer LaunchServices grace guard. Expiry terminates only the
disposable scratch process/wait and leaves no passing sample or receipt.
A five-second launch-settling interval precedes the model-free idle window.
Immediately before repeated Refine measurement, one bounded unmeasured
scratch-app process verifies the selected Whisper model, tokenizer, and
diarization artifacts, then executes the real Refine draft over the identical
public AIFF. Only a nonempty completed draft permits the bounded caller to
publish the exact owner-only mode-0600 `refine-runtime-preparation-v2` marker;
load-only v1 evidence is rejected. Missing/duplicate/relative preparation-audio
arguments, failure, cancellation, timeout, and late results cannot qualify.
The three measured Refine processes remain independent and start without an
app-resident runtime. First inference is explicitly exercised outside sampling,
without claiming a specific cache cause, first-ever latency, disk cost, or UX.
Refine then runs as a
draft-only operation in a separate process against one host-generated,
non-silent English AIFF containing only fixed public text. The runner verifies
the models again before sampling and bounds execution to 60–3,600 seconds;
model download is not part of either preparation or measurement. Summary runs
in another cold process, verifies
the pinned Qwen3.5 MLX descriptor before sampling, inserts a fixed public
English meeting/cast/transcript into the disposable database, and measures the
real `RegenerateSummary` ApplicationKit workflow through successful
transactional persistence. Ask runs in a third cold process, requires
already-installed Apple Latin embedding assets and available Foundation Models,
and measures the real `AskMeetings.local` workflow over the same fixed corpus,
after explicitly indexing that disposable corpus outside measurement. The
measured request includes deterministic bilingual expansion, corpus-read-only
progressive hybrid retrieval, and generated answer. It emits no sample without citations and
nonempty generated text. Indexing runs in a fourth cold process,
prepares already-installed Apple Latin assets before sampling, inserts 1,024
fixed public English segments into the disposable database, and measures
`IndexSemanticCorpus` until every row is embedded or deliberately excluded.
Recording plus indexing runs in a second real windowed recording process. It
prepares the same indexing workload before measurement, arms its probe before
Start, and begins indexing only after Start succeeds. The recording stays
active until indexing validates. Process metrics freeze before Stop, while the
observer remains long enough to retain terminal outcomes for spans already
active in the measured window and rejects Stop-only spans. Every bounded model
operation shares one configurable hard timeout, and the concurrent sample
requires both successful indexing validation and successful Stop. Recording
plus batch runs in another real recording process. It resolves the shared
Parakeet runtime before measurement, starts the fixed public AIFF through the
production post-capture batch lane only after Start, retains capture until the
bounded file transcription returns nonempty speech, then applies the same
freeze-before-Stop and fail-closed publication boundary. Diarization and
summary are intentionally outside this independently attributable cell.
Every launch requires `-use-temp-store`, so the benchmark meeting database and
audio stay disposable. The same policy composes a process-local secret store
and a unique temporary participant-identity root, so resource and UI
automation never inspect or mutate the host Keychain, voiceprint, or
participant-voice gallery. Production keeps the Keychain-backed store and
durable identity root. `AppStorageIsolationPolicy` allows only hidden
recording/recording-plus-indexing/recording-plus-batch/Refine-preparation/
Refine/Summary
benchmarks to reuse the normal verified Portavoz model cache. Ask and indexing
use OS-managed assets and keep the disposable model root. Regular
`-use-temp-store` automation still receives an empty model root.
The resource
dispatcher also returns from app initialization before normal sync,
recovery, provider discovery, or legacy-dictation retention can start; it detaches
the AppKit delegate from product services. The runner refuses a dirty worktree,
never targets the notarized installed app, removes the private
fragments/fixture on failure, and publishes the receipt only after all
fragments validate.

Local voice enrollment is composed in `AppServices+LocalVoiceIdentity` and
enters `ApplicationKit.ManageLocalVoiceIdentity`. The use case bounds requested
duration, requires at least four seconds of finite samples, and owns
capture/extraction/persistence order. The app
adapter owns `MicrophoneSource`, raw versus echo-cancelled capture, guaranteed
stop on success/failure/cancellation, shared verified diarizer loading,
transient voiceprint extraction, utility-priority encrypted storage, and
diarizer invalidation after successful mutation. Settings changes its enrolled
state only after deletion succeeds. It preserves its fresh
twelve-second echo-cancelled path. Onboarding preserves both first-listen sample
reuse and fresh twelve-second raw capture. These views render progress/results
without importing AudioCaptureKit or DiarizationKit. Temporary-store launches
return no enrolled identity and never inspect or mutate host biometric state.
An existing encrypted identity with missing or malformed Keychain material now
fails closed before status or enrollment can replace it. Settings keeps that
state visible, offers Retry and an explicit destructive reset, and changes the
enrolled state only after a reported success. The deterministic unavailable
fixture is active only with temporary storage, so its status and reset journey
cannot reach the host identity.

Local summary-provider discovery is composed in
`AppServices+LocalSummaryProviders` and enters
`ApplicationKit.DiscoverLocalSummaryProviders`. One typed profile describes
Apple Foundation Models availability, the running Ollama models, physical
memory, and available disk. The pure policy admits Ollama only when at least
one nonempty model name is not classified as OCR, embedding, reranking, or
Whisper work; models in those categories are not presented as summary-ready.
A model that Ollama runs on its own servers is never offered or recommended
(D737). When an earlier version saved one, Settings names it
(`settings-summary-ollama-cloud-model`) and a refused summary opens the setup
alert instead of a generic failure.
`ConfigureInitialSummaryProvider` writes only when the preference is absent.
Its main-actor UserDefaults adapter re-checks at the guarded write and reports
whether the write won, preserving an explicit user choice made during startup.
The app adapter retains Foundation Models checks, content-free localhost
requests, hardware/disk facts, model DTO mapping, and UserDefaults persistence.
Settings and Onboarding consume the same typed recommendation and localize its
headline, reasons, and setup action; neither surface probes providers or owns
clean-install policy (D108).
Disposable UI-test composition never probes host Ollama, memory, or disk; it
uses a bounded profile while preserving the explicitly simulated Apple
capability, so provider guidance and screenshots are reproducible.

Settings device resources are composed in `AppServices+SettingsResources` and
enter three capability-neutral ApplicationKit workflows (D109). Microphone
enumeration exposes stable UIDs and display names while the app adapter retains
`AudioDeviceCatalog`. Recording-root inspection and updates expose current and
default locations plus ordered progress while the adapter retains
`RecordingsLocation`. Its `migrateRoot` operation owns filesystem migration
and marker publication together; a failed marker write/reset compensates the
moves before the adapter returns an error. Remembered-voice management exposes summaries without
embeddings while the adapter retains encrypted `VoiceGallery` access on a
utility executor. Every mutation first reads the authoritative gallery and
propagates key, authentication, and decoding failures before any overwrite.
SwiftUI renders an initial loading anchor so the first gallery read cannot be
lost with an empty conditional section, retains verified rows on a failed
reload, and keeps Retry plus explicit reset visible. Disposable test
composition never reads or mutates the host gallery; its unavailable fixture
is legal only behind temporary storage. SwiftUI keeps only native folder
selection, preferences, localized progress, and result presentation.

Pre-meeting reminders are composed in `AppServices+MeetingReminder` and enter
`ApplicationKit.ResolveMeetingReminder` (D110). The workflow receives one
sampled time, the configured lead, and the session's reminded identifiers. It
short-circuits before calendar access when disabled, selects the deterministic
earliest due event independent of source order, and returns display minutes
from the same sampled time. The private app adapter retains UserDefaults,
`Date`, and `CalendarAttendeeSource`; the EventKit projection runs on a utility
task. `MeetingReminderController` retains only minute scheduling, session
deduplication, floating-panel lifecycle, and the recording route. Optional
calendar failures remain a silent no-notice result, matching the released UX.

Passive active-call detection complements calendar reminders without requiring
calendar, microphone, or screen-recording permission: `AudioProcessCatalog.activeAudioProcesses`
inspects Core Audio's process-object list for `kAudioProcessPropertyIsRunningInput`
on known meeting apps and browsers (`MeetingAppDetector.activeCallSignals`, merging
helper processes into their app and prioritizing native call apps over browsers),
and `PortavozCore.ActiveCallDetector` confirms sustained microphone activity
(`4 s`) before `ActiveCallNudgeController` presents a non-activating floating
banner (`ActiveCallBannerView`) offering one-click recording. Output-only media
never triggers a nudge. A recording, a dismissal or the 120 s auto-dismiss
silences that call until it ends (`>= 30 s` quiet), however long it runs. The
banner stays hidden, without being dismissed, while `RecordingController.canStart`
is false (processing, a failed input save, a storage move) or the calendar
banner is visible, and returns once both clear. Settings › General
(`settings-active-call-nudge`) toggles it; turning it off resets the detector.
`AppServices` owns both floating prompts (`startFloatingRecordPrompts`, skipped
with temporary storage), so they keep running with the library window closed,
and `presentRecording(for:)` reopens that window for a Record click.

`MeetingAppDetector.catalog` is the one table of recognized apps: bundle ID,
fallback display name and kind. Meeting-first apps (Zoom, Teams, Slack, Discord,
Webex, FaceTime, Tuple, RingCentral, Dialpad, GoTo, 8x8 Work) and browsers
(Chrome, Safari, Arc, Dia, Edge, Brave, Firefox, Vivaldi, Opera, Comet) are
tapped when they run at Start. Messaging-first apps (WhatsApp, Signal, both Telegram
clients, Loom, Lark/Feishu, Gather) still raise the nudge, but the per-app
system tap includes them only when one of their processes is running microphone
input in the Core Audio snapshot taken at Start, that is, when they are already
in a call. Their notification sounds,
voice notes and playback therefore never reach "Them". `MeetingAppDetector.tapSelection`
is the pure rule: it maps helper processes to their app with
`AudioProcessCatalog.canonicalBundleID`, which accepts the exact ID, a
dot-delimited child, or a `-helper`/`_helper` suffix ending the ID or followed by
`.`, `-` or `_`, never a lookalike prefix. It then adds the
helpers of each tapped app, idle ones included, and the same apps' later
processes join the tap during the recording (spec 01). Safari plays calls from
`com.apple.WebKit.GPU`, as every app with a web view does, so
`AudioProcessCatalog.owningBundleID` counts that process as Safari only when
macOS holds `com.apple.Safari` responsible for it. That owner comes from
`responsibility_get_pid_responsible_for_pid`, which is not public API: it is
looked up at runtime, and without it the process stays out of the tap. Dia is
built on Arc's framework and its helpers report `company.thebrowser.browser.helper`,
so the same owner lookup tells Dia from Arc; with any other owner, or none, they
count as Arc.

After Start, `MeetingAppDetector.updated` decides which apps join an active
per-app tap: those that two polls in a row hear in a call. A meeting-first app
counts while it records or plays, since a muted one may only play; one that
merely opens never joins, so it does not rebuild a live tap. A browser or
messaging app counts only while it records and plays together; a voice note or a
voice search records without playing. An app that joined stays until Stop, even
after its call ends: its later notifications, voice notes and media also reach
"Them". **Capture all system audio** keeps an admitted messaging app only if it
is recording or playing at that moment. `LiveTapSelection` holds that growing selection, and
`RecordingTappedAppsModel` shows each new name in the stage and in the capture
note, which returns if the user had dismissed it.

At Start, Dia, Vivaldi, Opera and Comet qualify only once one of their processes
is registered with Core Audio, because a per-app tap of an app with none fails
to start. When nothing qualifies at Start, the recording falls back to
the global tap, built with `ProcessTapSource(globalExcludingProcessIDs:)` so the
chat apps left out, and every Core Audio process of theirs known at Start (idle
helpers included), stay excluded. Running-app lookups compare bundle IDs
case-insensitively. A global tap's exclusions stay as decided when it was built
(GAPS, "A global tap keeps its chat exclusions").

`PortavozCore.CalendarEventMatchPolicy` is the one calendar matcher for the
nudge's title (`ActiveCallCalendarMatcher`) and for speaker-name candidates
(`CalendarAttendeeSource.attendeesByEvent(around:)`, which feeds Suggest names, its 1:1
shortcut and Today's rename popover for a meeting without a linked event). Each caller passes a named window:

| Preset | Lead | Trail | Handoff |
|---|---|---|---|
| `activeCallNudge` | 5 min | 0 | 5 min |
| `attendeeLookup` | 15 min | 10 min | 5 min |

All-day events, events of 23 h or more, events whose end is at or before their
start, and events the user declined (the current user's attendee status is
declined) never match. A missing end counts as one hour. The upcoming-events
feed keeps its own rule: it lists events whose end is still ahead and stores a
zero-length end as no end, so the nudge treats such an event as one hour long,
while attendee lookup, which reads EventKit directly, skips it.
The most recently started ongoing event wins, unless it ends and the next event
starts within the handoff window: then the next one wins (10:57 between a
10:30–11:00 and an 11:00–11:30 meeting names the 11:00 one). With nothing
ongoing, the nearer of the soonest event within the lead and the latest event
ended within the trail wins, the upcoming one on a tie. Identical starts prefer
the later end, then the smaller provider identifier. The result is every event
sharing the winner's exact start and end, ordered by identifier, so one meeting
synced into two calendars contributes both attendee lists. The attendee
lookup's wider lead and trail cover waiting rooms and overruns; its handoff
stays at five minutes so a recording late in one meeting does not take the next
meeting's names.

`AppServices` also owns one process-scoped `SpotlightIndexer` actor
(D85/D326/D329). Launch and every searchable mutation call
`requestSearchReconciliation()`; requests
coalesce for 250 ms and are not tied to a `ContentView` lifecycle. The actor
loads one consistent StorageKit projection, hashes every published field into
a compact mode-versioned client state, skips unchanged publication, and retries
failures after one and five seconds. Its private backend replaces the named
`app.portavoz.search.v3` index under complete protection in 500-value batches.
Those values are native meeting/person/commitment App Entities, and the client
state leads with the index format, so an index published in an older format is
replaced instead of accepted stale. The entity adapter
uses task-local Core Spotlight references to satisfy strict Swift 6 isolation.
It removes the older named/default indexes only after v3 is ready. Failed
cleanup remains retryable; the first success records a versioned marker instead
of issuing the same delete on every unchanged reconciliation or future launch.
Temporary UI-test stores disable OS indexing. Internal status and content-free
OSLog attempts are diagnostic only; no meeting content is logged. A new request
after terminal retry exhaustion starts a fresh recovery, and one that arrives
while the final status is being published starts another pass.

**Settings › Data & privacy › Spotlight & Siri** chooses the level (spec 05). New
installs start at title and summary; an install that had already published its
index keeps summary and transcript; an unknown stored value falls back to title
and date. Changing it reindexes at once. **Exclude from Spotlight** in a
meeting's More menu deletes its entity immediately and reindexes; a failed save
shows an alert. Each row of the audio import queue has the same control
(`import-queue-spotlight-<id>`), so picked and dropped files can be excluded
before their transcript exists. The privacy receipt states what Spotlight and
Siri see of that meeting. Commitment reminder notifications never carry meeting
content, so the exclusion does not affect them.

Meeting bodies are correction-fenced before they reach either backend (D329).
StorageKit contributes accepted text only when no active text-affecting edit
owns that source row and substitutes current `replaceText` material through the
same D313 projection used by Library search. Speaker-only edits preserve text;
split/merge/suppress targets remain absent until structural search identity is
defined; restore makes accepted text eligible again. Summaries publish only
when their generation provenance matches the effective overlay, so a known-
stale or malformed summary cannot remain findable after a transcript edit.
Successful text and structural correction actions wake reconciliation only
after persistence; failed actions do not. The index attributes and availability
boundary do not change, and the existing client-state digest observes the
resulting body without retaining correction metadata.

`AppServices` also owns one process-scoped `MeetingSyncModel` (D97). Production
composition creates the platform-neutral D96 lifecycle and an inert
`CloudKitMeetingSyncPlatform`; no container or account request occurs until
stored account-scoped consent or explicit Enable permits it. The model
serializes manual lifecycle work, preserves explicit actions FIFO while an
operation is suspended (including draining past actions made inapplicable by an
earlier Pause), and coalesces content-free StorageKit journal,
`CKAccountChanged`, retry-clock, and silent-push wakeups into the same bounded
cycle. A journal observation that ends or fails reopens after a wait that
doubles from 1 s up to 64 s, never immediately. It registers for remote
notifications only while sync is enabled.
Temporary-store/XCUITest composition injects a deterministic in-memory client,
never probes the host signature/account/APNs/transport root, and exercises the
same bilingual Settings states and actions.

`AppServices` also owns one process-scoped `LibraryMarkdownBackupModel` (D99).
It submits one destination to `ExportLibraryMarkdownBackup`, maps typed progress
and fatal/partial completion into localized state, rejects a competing run, and
outlives the Settings scene that started it. Private app adapters render the
canonical `MeetingExporter` document at utility priority and publish it through
an atomic UUID temporary file plus a same-directory non-replacing move. The
filesystem adapter returns a collision instead of replacing disk content, so
the application allocator advances its portable suffix. Temporary-store UI
tests may inject only the destination path; production always uses the native
folder panel.

`AppServices` composes one `AskMeetings` workflow and exposes it through one
main-actor app client. Each `ContentView` owns a per-window `AskModel`; the
resident command palette owns one process-scoped `CommandPaletteModel`. The
app client also composes the protected canonical-person catalogue and
`LoadPersonCommitments`. Each full Ask model may therefore own one subordinate
`AskMemoryModel` without giving SwiftUI a store or graph adapter. The models
own answer/search tasks and generations, and the palette resets both on
close/reopen. Full Ask additionally owns the pending question, lexical/fused
citations, cumulative generated text, and distinct finding/refinement/generation
presentation phases. Submitting a nonempty draft while another answer is
pending cancels and replaces it instead of disabling the input. Every
progressive update crosses the same request-generation fence; cancel or
navigation clears pending state and rejects late work. Completed conversation
state retains only the newest 20 exchanges, and the task captures its model
weakly so an uncooperative provider cannot retain a closed window. The command palette and
other consumers retain final-result behavior. The full Ask model additionally
owns a bounded source-meeting catalog task and explicit selected identity. It
does not auto-select a meeting; failed or empty catalogs remain visible and
retryable. The source and exact-meeting controls have stable `ask-source-*`
identifiers, and menu choices include the localized start date so repeated
meeting titles remain distinguishable. AppKit owns panel lifetime,
keyboard activation, clipboard, and window navigation only. The composition
root also injects one
`AppAskPipelineTelemetry` adapter (D192). It maps only the closed Ask operation,
stage, milestone, and outcome enums to Points of Interest intervals and exposes
an explicit observer seam for benchmark processes; user text and durable
identity cannot enter the adapter. Full Ask and palette citations publish the same exact,
meeting-scoped seek request before opening Meeting Detail. The destination
consumes it after playback is ready; if that meeting is already open, its
detail observes the identity-bearing request directly instead of depending on
a no-op route assignment to reconstruct the view (D100).

D361 adds a segmented **By person** surface only to the full Ask window. Its
per-window owner requests 21 canonical people, displays 20 plus overflow, and
accepts only an exact currently displayed `PersonID`. It loads at most 100
current commitment facts, validates every typed relationship and exact source,
and routes evidence through the existing meeting seek. Person search and graph
loading keep independent tasks and generation fences; switching surfaces or
closing the window cancels hidden work. Typed abstention, malformed evidence,
and an operational read failure remain separate states with explicit retry.
The existing free-form Ask, command palette, CLI, MCP, and meeting briefs do
not inherit this query, and no Foundation Models capability is required.

## Exact decisions by topic in Ask (D362)

Full Ask adds **By topic** as a third segmented surface. Its subordinate
`AskTopicMemoryModel` owns a 21-row confirmed-topic request, 20 visible choices,
overflow disclosure, an exact selected `TopicID`, and a maximum 100-row current
decision read. Topic search and decision loading have independent task and
generation fences; surface changes and window teardown cancel hidden work, and
late results must still match the selected identity before publication.

The view renders only synthesis-validated confirmed decision-about-topic facts
and exact evidence buttons. Typed abstention, malformed evidence, and an
operational read failure remain distinct with retry; no state silently falls
back to free-form Ask. Every interactive control has an `ask-topic-*`
accessibility identifier, uses localized English/Spanish copy, and reuses the
existing meeting-and-timestamp navigation. The surface needs no Foundation
Models capability; physical VoiceOver and independent hardware validation are
still external evidence.

## First confirmed discussion by topic in Ask (D363)

The existing **By topic** surface now exposes a subordinate native memory-view
selector, initially **Current decisions** or **First confirmed discussion**. The
selected job is retained while changing exact topics, but changing the job
cancels any in-flight fact read and clears its visible result. Search remains a
separate bounded task, and closing or leaving Ask cancels both lanes.

First-discussion presentation accepts only one complete, source-backed
topic-to-meeting fact for the selected `TopicID`. The card names the exact
meeting and confirmed occurrence date, uses deliberately narrower wording than
“first ever”, and provides one evidence action through the existing exact seek
route. Partial pages, extra facts or sources, mismatched topic/meeting identity,
and inconsistent occurrence time render an explicit verification failure.

The picker, both segments, load action, card, and evidence action have stable
`ask-topic-*` accessibility identifiers and localized English/Spanish copy.
The temporary-store graph fixture drives an independent bilingual XCUITest that
switches jobs, loads the first discussion, and follows its source to 00:03.
No Foundation Models or Tahoe-only API is involved; physical VoiceOver and
independent Tahoe validation remain external.

## Confirmed decision changes by topic in Ask (D364)

The **By topic** memory picker now has three localized jobs: **Current
decisions**, **First confirmed discussion**, and **Decision changes**. The third
job reuses the exact selected `TopicID`, the existing load button, and the same
per-window generation-fenced fact task. Switching jobs clears the previous
result and cancels its read; a late conflict page must still match both the
request generation and selected job before it can render.

Each conflict card shows the successor statement as **Changed to** above the
replaced statement and retains the confirmed relationship time. It exposes
every exact source while moving the fact's successor primary source to the first action;
both successor and earlier evidence remain independently navigable. Stable leaf-
level `ask-topic-conflict-*` and button-level
`ask-topic-conflict-evidence-*` identifiers avoid the macOS SwiftUI container-
identifier propagation that can hide nested controls.

The temporary-store fixture creates a separate source-backed earlier decision,
leaves it unlinked to the topic, confirms the existing linked decision as its
successor, confirms their supersession, and projects the real disposable graph.
An independent bilingual XCUITest verifies both statements, both exact source
actions, and the successor seek to 00:03. The app path adds no Foundation
Models or Tahoe-only dependency; physical VoiceOver and independent
Tahoe validation remain external.

## Active blockers for one exact commitment in Ask (D365)

Each validated current-commitment card in **By person** now has a localized
**Show active blockers** action. The presentation model accepts only a
`CommitmentID` still present in the currently displayed exact-person result;
unknown, stale, or previously selected identities start no read. Its nested
task is weak, cancellable, and independently generation-fenced so selecting a
different commitment, changing person, reloading commitments, leaving Ask, or
closing the window rejects late publication.

The inline result shows each confirmed blocking decision, the exact commitment
it blocks, confirmation time, and every current transcript source with the
blocker-confirmation source first. Stable leaf identifiers use
`ask-memory-blocker-*`; every evidence action uses
`ask-memory-blocker-evidence-*`, and retry remains a separate accessible
control. Honest no-blocker, unavailable commitment, preparing projection,
invalid evidence, and operational failure states never collapse into an empty
success.

The temporary-store fixture confirms the existing exact commitment, creates
and confirms a separate Spanish security-review decision, explicitly confirms
the causal blocker, and projects the real disposable graph. Its evidence
meeting reuses only the fixture's synthetic audio so the independent bilingual
XCUITest can verify both exact sources and follow the blocker source to 00:04.
No user library, model, inferred causality, network, or Tahoe-only API is
involved; physical VoiceOver and independent Tahoe validation remain
external.

## Confirmed changes since one exact meeting in Ask (D366)

The **By topic** memory picker now has four jobs and uses a native radio group so
the localized choices remain legible instead of compressing into four segments.
**Changes since** appears only after one exact canonical topic is selected and
requires a second exact selection from a bounded title-only meeting catalogue.
The catalogue requests 21 newest-first meetings, renders 20 plus overflow, and
uses title search only for discovery; the load control stays disabled until one
currently visible `MeetingID` is selected.

Each candidate shows the actual temporal boundary used by the query: **Ended**
for completed meetings, or **Started** when no end exists. Empty titles,
duplicate identities, non-finite dates, end-before-start aggregates, and
oversized responses fail closed. Search and fact work use weak cancellable
tasks; topic, job, query, or anchor changes clear visible results, and a late
relationship page must still match the captured topic, anchor, job, and
generation before it can publish.

Result cards use the same strict relationship component as **Decision changes**
while keeping independent `ask-topic-change-since-*` identifiers. The selected
baseline remains visible, both successor and replaced statements remain visible,
and every exact source remains independently navigable with the successor
primary source first. Meeting search, options, selection, change, retry, result,
and evidence actions all have stable identifiers and localized speakable labels.

The temporary-store fixture reuses **Planning baseline** as the exact earlier
anchor and the real projected relationship already confirmed for `model
rollout`. The bilingual XCUITest searches and selects that exact meeting,
verifies both Spanish statements and both evidence paths, then follows the
successor source to 00:03. It touches no user library, network, Foundation
Models, new storage authority, or Tahoe-only API; physical VoiceOver and
independent Tahoe validation remain external.

## Exact graph query timing in the app (D367)

The app composition root injects one process-scoped
`AppMeetingMemoryGraphQueryTelemetry` into every direct exact graph use case:
person commitments, commitment blockers, decision history, first discussion,
decision changes, and changes since. All released UI reads therefore reach the
same adapter through their use cases. The optional ApplicationKit graph-fact
workflow can compose those measured boundaries explicitly instead of adding an
outer interval; ordinary Ask, palette, CLI, MCP, and meeting-brief behavior
remains unchanged.

The adapter maps the ApplicationKit trace to a Points of Interest interval
named **Memory graph query**. Its begin message contains only the closed job;
its end message contains only the closed terminal outcome. A lock protects the
process-local active-interval and observer dictionaries, and callbacks execute
only after that lock is released. Observation uses explicit add/remove tokens,
so a controlled performance probe cannot leave an accumulating callback after
its lifetime ends.

No SwiftUI state, copy, accessibility identity, graph authority, database
schema, model, or support export changes. No identity, text, source, count,
abstention reason, or error description reaches OSLog, persistence, or a
network. The signposts make local Instruments runs possible; they are not an
accepted Tahoe performance receipt by themselves.

## Isolated graph query timing runner (D368)

`--bench-graph-queries` owns the app process before normal background services
start. It is admitted only with `-use-temp-store` plus the complete public
`-seed-demo`, `-seed-ask-memory`, and `-seed-ask-topic-memory` fixture. Fixture
seeding disables its normal search-reconciliation wake, so Spotlight, semantic
indexing, graph maintenance, sync, recovery, provider discovery, and resource
monitoring do not compete with the measured window. The runner waits for two
nominal thermal observations, requires AC power and Low Power Mode off, performs
one unmeasured warmup, and has a six-minute process deadline.

One removable observer surrounds only the measured six-query rounds. Exact
fixture lookup must resolve one person, commitment, topic, and baseline meeting;
every use case must return a non-empty fact page. The strict probe rejects
duplicate, unmatched, incomplete, late, failed, cancelled, abstaining, missing,
or excess events. It writes one mode-0600 fragment without replacing an existing
file and exits; it never opens the real library.

`run-meeting-memory-graph-query-receipt.sh` refuses a dirty worktree, requires
one real Developer ID identity, builds one isolated Release app, gives it a
separate bundle identity, verifies that its app and embedded frameworks share
the signing team, and collects at least three fresh app processes. It rejects
ad-hoc signing because hardened-runtime library validation cannot load a
separately ad-hoc-signed embedded Sparkle framework. The Python assembler
accepts only the exact fragment schema, rejects duplicate JSON keys and
non-finite/non-monotonic durations, requires identical host/iteration evidence,
and atomically publishes a content-free receipt bound to source commit, version,
and build. This is a field-evidence input, not a product feature, UI control,
latency threshold, or supported-host certification.

The hidden Ask resource mode installs one observer only around its disposable
`AskMeetings.local` call (D193). `AskPipelineRunProbe` accepts exactly one
answer trace, one completion for every declared stage, first evidence, first
observable token, and successful terminal completion. It samples process CPU
and monotonic wall time at event boundaries, rejects invalid lifecycle or
digest evidence, and atomically writes an owner-only, non-overwriting sidecar
beside the broad resource sample. Fixed-corpus identity and citation validity
are resolved locally after the operation. D196 explicitly indexes the
disposable fixture through the shared coordinator before the observer and
measured Ask window begin; schema-2 evidence proves pending-at-seed, ready-
before, and ready-after counts. No product window, normal Ask model, or
persisted meeting ever reads benchmark state.

`AppServices` owns one process-scoped `FirstRunModel` and one process-scoped
`LocalDataLedgerModel` (D101). `ResolveFirstRunExperience` decides whether one
restored main window presents setup from force/automation/completion flags and
an efficient live-meeting count; model downloads and permission readiness are
not eligibility inputs. Existing-library suppression is remembered, a failed
read keeps guidance available, and cancellation leaves resolution retryable.
The local-data receipt loads meeting count, allocated audio bytes, and local
encrypted-voice count concurrently through independent ports. A failed source
renders unavailable only for that tile, while a measured zero remains zero.
Its network tile states explicit-action/opt-in policy rather than claiming an
unmeasured byte count.

Onboarding's explicit model preparation has one presentation state: idle,
preparing, ready, or a closed failure category. Network, disk-space and
interruption failures offer a localized recovery message; a `ModelStore`
`outOfSpace` failure is storage, and other wrapped transfer failures are
network. Disk-space detection follows Cocoa out-of-space and POSIX
`ENOSPC`/`EDQUOT` through underlying errors before classifying a `URLError`;
unknown failures never display raw paths, URLs or error descriptions. Retry admits one load at a
time. Continue without models and Skip remain available, and Back retains the
observed result for this presentation. Dismissing or moving between steps does
not cancel the AppServices-owned shared model task or change its lease/release
policy. Model failure does not mark setup ineligible or remove audio-first
recording. A disposable-store-only fixture supplies a first failure and then
success without downloading models.

First Listen owns a separate generation-fenced microphone/caption session.
It resolves the optional SpeechAnalyzer asset before microphone start; when
that asset or the analyzer is unavailable the caption capability resolves
unavailable ("Live captions are unavailable right now. Recording still
works.", or below macOS 26 "Live captions in this preview need macOS Tahoe or
later. Recording still works.") without changing the same capture cleanup contract. Continue, Skip, root dismissal, retry, and task
cancellation invalidate the session, cancel the caption consumer, and await the
microphone and analyzer teardown before any stale result can publish. This
ordering prevents a cold framework wait from buffering live microphone chunks
without a consumer and prevents a departed onboarding step from continuing to
listen.

The per-window `LibraryModel` submits an upcoming event to
`PrepareMeetingBrief` (D101). The workflow reuses Ask evidence, ranks related
meetings, overlaps one batched latest-live-General-summary projection with the
open-commitment query, and accepts optional synthesis only when its source
index maps to a related meeting. The app adapter retains Foundation Models and
already-authorized EventKit access; opening or refreshing the Library never
prompts for Calendar access on its own.

Meeting Detail document actions enter ApplicationKit (D105). The in-memory
preparation workflow loads one coherent detail and latest General summary,
renders canonical Markdown once through an injected adapter, and returns
Markdown/PDF bytes with the released title-based suggested filename to the
native save surface.
Secret-Gist publication reuses the explicit document publication workflow.
The app adapter performs utility-priority rendering, resolves the GitHub token
only after local document admission, and constructs the gateway-backed secret
publisher. The view retains only the user gesture, off-device confirmation,
native panel state, and localized success or failure presentation;
`MeetingDetailModel` owns the request and typed result effects.

Participant voice-memory actions also enter ApplicationKit (D105). The workflow
loads one coherent detail, limits suggestions to unnamed non-user speakers,
degrades optional gallery or extraction failure, applies one-to-one matching,
and accepts persistence only for an explicitly requested currently named
non-user speaker. The app adapter owns recording paths, transient embeddings,
pyannote/ModelStore loading, encrypted gallery access, utility scheduling, and
disposable-test isolation. Meeting Detail retains suggestion chips, explicit
acceptance and remember gestures, and localized results without handling
biometric storage or model policy. The route-owned model keeps one-shot
suggestion state and every voice-memory action/effect.

Transcript/calendar speaker naming enters ApplicationKit (D107). The workflow
loads one coherent meeting detail, excludes `Me` and already named speakers,
requests optional attendee candidates through a port, invokes an untrusted
proposer, and independently verifies each normalized name as complete tokens in
a real transcript line or calendar candidate. The workflow derives typed
evidence from that source, not model-authored prose. The app adapter owns
EventKit authorization and the Foundation Models proposer. The route-owned
model owns loading, suggestions, removal only after successful explicit
persistence, and visible failure effects. Meeting Detail retains only inert
chips, typed evidence presentation, and the explicit acceptance gesture;
calendar-backed confirmations retain calendar alias provenance.

Meeting Detail title, summary-structure, and chapter-label suggestions enter
ApplicationKit (D111). One workflow admits only template-like meeting titles,
General summaries, and untitled chapters; maps proposed structures to the known
recipe catalog; and trims, bounds, or rejects generated labels before they
reach presentation. Ordinary generator failures degrade independently, while
cancellation propagates so a newer meeting revision can retry. The private app
adapter owns Foundation Models availability and the concrete title,
meeting-type, and chapter generators. `MeetingDetailModel` owns one-shot state,
request identity, revision fencing, cancellation retry, and explicit
dismissal. Title, text-name, remembered-voice, recipe, and thin-summary
suggestions each expose a separate minimal dismiss action; dismissal mutates
only route-local presentation state. SwiftUI renders inert suggestions and
sends acceptance actions only.
A failed title rename preserves the suggestion and visible error, and requests
Spotlight reindexing only after persistence succeeds.

Summary detail (D609) is a radio picker in Settings → Intelligence
(`settings-summary-detail`, UserDefaults `summaryDetail`, Standard by default).
Post-capture summaries and every Meeting Detail regeneration use it unless the
Regenerate menu's Detail submenu (`detail-summary-detail-menu`, items
`detail-summary-detail-<level>`) picks another level. Every level runs on the
selected engine. The thin-summary chip offers a detailed regeneration and
measures the meeting by wall-clock time capped where speech ends; accepting
or dismissing it retires the chip until Meeting Detail is opened again. A local
engine that fails to generate shows "Summary couldn’t finish" with a shorter
detail level as the first suggestion, instead of "Summary needs setup". A manual
rename or an accepted name or voice suggestion that changes a speaker's shown
name awaits `ApplySpeakerRenameToSummary` before reindexing; a failed rewrite
leaves the old name in the summary and never fails the rename.

Names applied after capture (D694, spec 03) are read from `speakerNameProposal`
through `SpeakerNameProposalPolicy` and shown beside that voice's first line,
or in People when the line is not placed: "Name · from your calendar" or
"Name · by voice" (`detail-voice-auto-<label>`) with Undo
(`detail-voice-auto-undo-<label>`) and a keep cross
(`detail-voice-auto-keep-<label>`), both through `ResolveAutomaticSpeakerName`.
They are hidden while the meeting is `captured` or `processing`, so an Undo
never races the summary being written; a `needsAttention` meeting keeps them. While one choice is being saved both controls are disabled and a second tap
is ignored. Dismissing a suggestion chip declines the stored row of the live
speaker with that label and name, never a row an earlier cast left behind.
Undo restores the label in the transcript and the summary and keeps that name
from being offered again; when the name is part of a longer name in the
meeting, the sparing rewrite still removes standalone occurrences atomically in
the undo transaction while preserving the longer name, and queues a background
regeneration through the post-capture worker (`requeueSummaryAfterRename`). A summary that could not be
rewritten says so, and a
speaker renamed since is left alone with an alert. A manual rename retires the
mark. Stored suggestions appear as the ordinary name chips
(`detail-name-suggestion-<label>`) without pressing Suggest names, which stays
as a manual retry; dismissing one declines it, and Meeting Detail filters
`speakerNameDeclined` and any later-configured owner name across stored,
calendar, Suggest names, and voice chips. Opening a `ready` meeting with
unnamed voices and no stored proposals runs the no-model voice and calendar
step once, as chips only, without a calendar prompt. Voice matches on an opened
meeting are chips whatever their strength; a speaker is evaluated once per open
meeting, so that pass finishes even when a newer projection restarts the view's
suggestion task. Disposable launches with `-seed-voice-match` match the seeded
remote speaker without a gallery, Keychain or model;
`-seed-auto-named-speaker` names it "Marta" by voice with its Undo, and
`-seed-speaker-name-suggestion` stores "Nadia" for an unnamed `S1`.

Meeting Detail audio enters ApplicationKit (D112/D144). Playback preparation
resolves the current canonical system and microphone files through an injected
port, constructs one synchronized observable application facade, derives a
bounded capability-neutral waveform away from the main actor, and installs
dead-time and voice-focus filters before publication. `PlaybackTimeline`
(D605) treats transcript gaps of at least 20 s (speech padded by 1 s) as dead
time: the scrubber draws each such gap no longer than a tenth of the
conversation (at least 10 s), labels it with its real length when it fits, and
Skip silence, on by default, jumps over it. A gap label is measured
unconstrained and drawn only when it fits inside its gap with padding, so labels
never wrap, overlap the strip's edges or each other, or clip at the edge. Without a
transcript the scrubber stays linear and skipping falls back to waveform
silence. The scrubber is the meeting's voice strip (D671): `MeetingPlayerStrip`
(ApplicationKit) bins the Voices table's turns on the timeline's display axis,
so a shortened gap stays short and voices keep the Voices table's tints; with
nothing attributed, each waveform column louder than 0.06 takes amber when the
microphone was louder and grey otherwise. A turn is cut at each such gap, so
dead time stays track and the readout names nobody there. The detail view caches it
per core revision and prepared playback, never rebuilding it per tick. `VoiceStrip` draws it at `.player` size
(18 pt, radius 5) with the played part full and the rest dimmed, a 2.2 pt ink
playhead, the marked clip outlined in ink, and a 0.45-opacity ink tick at each
chapter that starts inside the audio. Each chapter title sits above its tick
in 11 pt (bold ink for the chapter under the playhead, medium ink 2 for the
rest), truncated before the next tick and left out when under 32 pt fit;
clicking one seeks to the chapter, and the titles are hidden from VoiceOver
because Marginalia's chapter list is the accessible jump. Click or drag on the
strip seeks; the strip is one adjustable element, "Playback position"
(`player-strip`), valued with the clock and stepping 10 s. Until AVPlayer
finishes a seek, its time observer leaves the playhead on the seek target, so
a paused click or an audio reload never snaps back to the old position. While Only my
voice or a Voices-table Only plays one voice, the strip draws only that voice
and playback skips the rest plus the dead time inside that voice's turns, so a
focus never plays silence even with Skip silence off (D689).
Under the scrubber, the one-row transport is play/pause (a 34 pt ink disc), back/forward 15 s (`player-skip-back`, `player-skip-forward`),
current time in ink with equal digit cells (`DisplayTimeText`, never the red
`now` tone, which is reserved for live status) over the total in ink 3, a
readout (`player-readout`) of the voice holding the floor at the playhead and
the current chapter ("● You · Kickoff", ink 3, nothing during a pause), then
quiet toggles that turn into ink pills while on: Skip silence
(`player-skip-silence`), Only my voice (`player-only-my-voice`, when you spoke;
the same focus as your Voices row's Only) and Reduce echo
(`player-clear-playback`, two-channel audio only), each `isSelected` while on;
then speed 1×–2× with preserved pitch (`player-speed`, a gauge glyph and the rate
in an outlined capsule) and an options menu (`player-options`) holding Mark
clip start/end (`clip-mark-start`, `clip-mark-end`). A `ViewThatFits` keeps that
row whole at every width: first the readout gives up its reserved room, then the
toggles drop their titles (their name stays in the tooltip and accessibility
label), then the clock shrinks and speed becomes its glyph (its rate stays in
the accessibility value).
The readout fills what the controls leave and never decides which variant fits. Meeting Detail reopens at the position where listening
stopped (D653): before preparing playback the model reads the saved position
(or the one it saved last, ahead of a write still in flight) and resumes there
unless it is within a second of either end; after compressing or trimming the
audio the new player opens where the replaced one stood, listened to or not,
and keeps its listening run; a pending route seek (a citation,
search hit or brief line) is applied afterwards and wins. The application
session reports a checkpoint on pause, one second after the last seek or skip,
every 10 s of playback, on reaching the end (position 0) and when the
route closes or the audio is prepared again; nothing is reported until the user
has pressed play, so opening or browsing a meeting never records listening.
An end counts as heard only when no voice is focused and the unfocused listening
that reached it started at least min(60 s, half the meeting) before the end: a
jump back keeps that run, a jump forward or a focus starts a new one, and
resuming a saved position continues it (D689).
Saves run one after another, so the last checkpoint is the one stored;
they are optional, so a failed read or write leaves playback as it was.
Quitting the app can lose up to the last 10 s of listening. A phrase ending exactly at the audio duration remains speech and prevents
tail trimming. When the last phrase ends at least five minutes before the
audio of a settled meeting, the toolbar's More menu offers "Remove … of silence at the
end…" (`detail-trim-silence`), confirmed in a destructive dialog
(`detail-trim-silence-confirm`); the player section shows progress
(`detail-trim-progress`) or the result (`detail-trim-message`) and the player
is prepared again on the shorter files (D607). A failed file swap attempts to
restore every original; any backup whose restoration fails remains beside its
channel for recovery instead of being deleted. Disposable UI qualification can
pause the ordinary application call before trimming through a bounded temporary-directory handshake; it is admitted only
with `-use-temp-store` and an explicit fixture argument. If processing is
pending or running after
cut copies are staged, the transcript commit rejects the stale admission and
the application discards those copies without swapping audio. The later
database-commit-to-file-swap interval is not an exclusive processing reservation. A marked clip is outlined on the voice strip (`player-strip`) and shows its
length, Export and discard below the transport. The waveform policy
admits 600 buckets by default and never publishes more than 2,000. The
AudioPlaybackKit worker reads the complete finalized channels, propagates route
cancellation into its detached task, and checks cancellation between 65,536-
frame chunks. Both channels are bucketed over one shared timeline, the longer
channel's duration, so a channel that stopped early ends early on the scrubber,
as it does in playback. Cancellation publishes no partial waveform and never edits,
truncates, or caches the authoritative audio. If both channel roles load, the
default `Clear playback` mix leaves direct system audio unchanged and admits
the microphone only around merged transcript-confirmed local turns. The toggle
restores the original mix without rewriting audio; mic-only recordings never
receive channel attenuation, and clip export follows the selected mix.
Compression uses an injected codec
port and treats every lossless (CAF/WAV/AIFF/AIF) channel as one failure-safe batch: an existing AAC
output fails closed, all generated files must verify before any original is
removed, and failures or cancellation remove only generated work. Clip export
re-resolves current files after compression. The private app adapter retains
`RecordingsLocation`, `MeetingAudioLayout`, and the concrete `AudioTranscoder`;
`MeetingDetailModel` owns one-shot preparation, invalidation, compression
state, player reconstruction, and typed export effects. Its playback task is
keyed to the audio directory rather than review revisions, so cancellation by
independent initial section updates cannot consume the only attempt. SwiftUI
retains only transport controls, drawing, and the native save panel.
After preparation publishes the player and waveform, that same view-owned task
delivers pending seeks before awaiting the coordinator's explicit optional
compression-permission refresh. Cancellation or invalidation prevents a late
refresh from enabling compression or resurrecting an invalidated session.
The model's read-only skill-preview request lives in a focused extension and
uses the existing explicit action-error mutation on failure.
`MeetingDetailModel` acquires an owner-tokenized playback lease from
`MeetingAudioPlaybackLeaseRegistry` (on `AppServices`) for the entire lifetime
of a prepared playback session and releases it synchronously on
`invalidatePlayback()`, `didDisappear()`, and `deinit`; a superseded load
releases only the lease it acquired. Manual compression from
that detail passes its own lease token (`ignoringLeaseToken`) so it never
rejects itself, while batch compression skips any meeting held open by a
playback session (D730). A retention removal reserves the directory in the same
registry: the reservation is refused while a lease is open, and a lease
requested during the removal is refused, so the detail keeps its text-only
layout instead of opening files being deleted and retries on its next load
(D731). Bundle export holds the same kind of lease while it reads and writes
channel files; audio already being removed exports as omitted.

Settings › Data & privacy › Database backups (`DatabaseBackupsSection`, D738)
lists the pre-migration copies with their date and size and deletes them after a
confirmation. `DatabaseBackupsModel` lives as long as the app: it applies the age
limit and lists again after launch, when the app becomes active, when the pane
opens and after a purge. The pane says separately that the folder cannot be read,
that a copy could not be removed, that copies stay because the library is damaged
(`settings-db-backups-kept-damaged`), and that a copy may have meetings this
library never had (`settings-db-backups-kept-other-meetings`). **Delete backups**
stays disabled while `prepareDeletion()` checks the library and lists the copies
again; then its confirmation says what can be lost, also when the library could not
be checked. After a failure or a damaged
library, expiry waits for the next launch or a deletion by the user.

Settings › Data & privacy › Recordings (`SettingsRecordingsSection`) observes a
process-scoped `AudioStorageSettingsModel` owned by `AppServices`, so closing
Settings never cancels an active batch compression or folder relocation.
`InspectRecordingStorageFootprint` walks both deduplicated `activeRoots()`
(skipping symlinks), surfaces `settings-recordings-audio-usage` (*Audio on
disk*) with duration-based reclaimable savings computed from
`AudioTranscoder.admittedBitrate`, audits aged unreferenced `Audio/` folders
past the 24-hour grace window when the custom root is mounted
(D735), and warns via
`settings-recordings-root-unavailable` when the configured custom recordings
folder is unmounted. When aged unreferenced folders are found, Settings renders
a conditional cleanup action (`settings-recordings-clean-orphans`) requiring
explicit confirmation (`settings-recordings-clean-orphans-confirm` /
`settings-recordings-clean-orphans-cancel`) that runs
`CleanOrphanAudioDirectories` under `RecordingStorageOperationMutex`
(`.orphanCleanup`, preempting background maintenance), re-auditing references
inside the mutex, acting only on the folders the dialog offered, reserving
playback removal locks, and moving each folder to the macOS Trash through
`RecordingsLocation.trashAudioDirectory`. A folder that cannot be moved stays in
place and is counted in `settings-recordings-orphans-status`, which also says
that space is freed only once the Trash is emptied. The confirmation belongs to
the section, not the conditional button, and is withdrawn when a refresh finds no
leftovers or fails. It says that no meeting in this Mac's library uses the
folders and warns that recordings from another Mac sharing the root, or missing
from a restored library, can be included. Copy always says "macOS
Trash" because "Recently deleted" is the app's own. A `-use-temp-store` run moves
folders to `scratch-trash` beside its redirected `Audio/` instead. Failed
recording starts (`StartRecording`), unstarted stops (`StopRecording`),
discarded recovery shells (`RecoverInterruptedMeetings`), failed or cancelled
audio import acquisitions (`LocalAudioImportFiles`), cancelled or rolled-back
bundle audio stages (`AppImportMeetingBundleFiles`), and aborted folder
relocations (`RecordingsLocation.performMigration`) clean up their empty or
staged directories so new orphans do not accumulate. Two device-local `UserDefaults` pickers —
`settings-recordings-auto-compress` (`AudioAutoCompressionSetting`: `.manual`
default, `.after7Days`, `.after30Days`) and `settings-recordings-retention`
(`AudioRetentionSetting`: `.keep` default, `.after30Days`, `.after90Days`,
`.after180Days`, `.after365Days`) — stay excluded from `PortableSettingsKey`
and decode unknown stored strings to their safe defaults (`.manual` / `.keep`,
D731). Enabling or shortening retention queries `CountExpiredAudioCandidates`
over the shared settled-age clock and requires explicit confirmation
(`settings-recordings-retention-confirm` / `settings-recordings-retention-cancel`),
whereas lengthening or switching back to *Keep audio* applies immediately
without a dialog. Process-scoped `AudioStorageMaintenanceModel` on
`AppServices` runs coalesced, budgeted `RunAudioStorageMaintenance` sweeps
(at most 5 meetings or 3 minutes per sweep, retention before auto-compression)
gated by `AppResourceGovernorMaintenanceGate` (`.maintenance + .mediaExport`,
pausing on active capture) and `RecordingStorageOperationMutex`, triggered on
launch, `NSWorkspace.didWakeNotification`, post-capture drain completion,
capture end, policy changes, and a 6-hour periodic interval; triggers before
`start()` or after `stop()` are ignored. A sweep that finds the mutex busy or
spends its budget retries after 30 seconds. Each retention removal re-reads the
current policy under the folder lock, so lengthening the window or switching
to *Keep audio* mid-sweep deletes nothing the new policy keeps, and the
database clear after a removal is not cancelled with the sweep. Automatic
compression re-reads its policy before each meeting the same way (*Manual*
stops the phase; the longer age wins) and re-checks the settled-age cutoff under the folder lock, so audio a
Refine just re-settled stays lossless. A folder whose removal or compression
fails counts toward the sweep's meeting budget and is skipped by later sweeps
until relaunch. Maintenance stays
disabled under `-use-temp-store` and pauses cleanly with zero disk or database
changes whenever a configured custom recordings folder is unavailable.
One `RecordingStorageOperationMutex` on `AppServices` serializes folder
relocation, batch compression, Meeting Detail compression, tail trim, and
background audio maintenance: a move
during any of them fails with `ManageRecordingStorageError.storageBusy`, the
maintenance sweep skips cleanly as busy, and the
others refuse with `RecordingStorageOperationError.busy` (*Another recording
storage operation is already running.*). Meeting Detail compression and trim try
the mutex only after taking the meeting's folder lock, so their wait behind
Refine never holds it. The batch holds the mutex for its whole run and uses a
non-blocking folder lock (`waitForFolderLock: false`), so a meeting currently
locked by Refine is skipped immediately instead of stalling the batch or
holding the mutex behind Refine. The maintenance sweep likewise takes the mutex
per meeting with a non-blocking folder lock and releases it between meetings. A move, batch, Meeting Detail compression, or trim that finds the
sweep holding it asks the sweep to yield (the same cancellation as capture
start) and retries for up to 2 seconds before reporting busy; the sweep resumes
30 seconds later. Capture start cancels a running
sweep; an AAC encode in progress stops before publication and keeps its
lossless originals.
Open-time reconciliation skips while the mutex is held. Each meeting's re-check
during the batch is `ready`-only and enforces the 7-day
`audioSettledAnchorDate` safety window by default (reusing
`canAutoCompressMeetingAudio`), so a meeting that needs attention or is
re-settled after listing is skipped. The default batch lists only eligible
`ready` meetings settled at least 7 days ago and runs sequentially with
cancellable progress (`settings-recordings-compress-existing` /
`settings-recordings-compress-cancel`) and stops before the next meeting when
capture starts; the meeting in progress finishes. Recent uncompressed meetings
appear under `settings-recordings-recent-excluded`, and the batch compresses
them only via `settings-recordings-compress-recent` (Meeting Detail's
`detail-compress-audio` has no age limit), which snapshots the offer and asks
for confirmation (`settings-recordings-compress-recent-confirm` /
`settings-recordings-compress-recent-cancel`) warning that originals cannot be
restored and refining later may separate speakers less accurately (especially
in Spanish). The result line counts
compressed, skipped (open in a player, no longer admitted, or nothing to
compress) and failed meetings. A failed footprint scan replaces the spinner with
*Couldn't measure audio on disk.* until the pane reopens.

`AudioClipExporter` and `AudioTranscoder` call
`AVAssetExportSession.export(to:as:)` and propagate its original errors.
Caller composition, clear-mix range, output replacement and cleanup stay local
to the exporter; compression still verifies every output before removing sources:
an output must be readable audio whose duration matches its raw original within
encoder padding (a fixed 0.5 s), so a truncated export never
deletes the only raw capture.
The bridge neither removes files nor changes the existing cancellation policy.

SwiftPM and the XcodeGen UI-test project link `ApplicationKit`. It exposes the
Sendable async `ApplicationUseCase<Request, Response>` contract and admits
capability dependencies only with characterized vertical workflows.
`DeleteMeeting` and `RestoreMeeting` use a narrow `MeetingLifecycleStore` port;
manual and launch-time purge coordinate a pure storage projection with the
private app `MeetingAudioFiles` adapter over RecordingsLocation and the local
filesystem. `RegenerateSummary` receives storage, glossary-preference, and
provider-resolution adapters; Meeting Detail submits one request and maps its
typed completion/cache/unavailability/failure result. Regeneration reuse is
recipe-scoped, reload selects the newest immutable snapshot across structures,
and all older per-recipe versions remain stored (D44/D45). Each direct model or
Apple translation-pivot attempt now carries provider/model metadata and creates
content-free terminal provenance. Exact cache hits create no run; successful
run + immutable summary + action items commit atomically, while failed/cancelled
attempts remain best-effort diagnostics. The app still presents the same silent
versus visible provider and persistence outcomes (D62).

Slice 2F moves external audio import through `ApplicationKit.ImportMeeting`.
`AppServices` now only samples platform preferences, constructs private
filesystem/model/provider adapters, provides typed progress and requests
search reconciliation after each settled import and again when the queue
drains, so long batches do not hide finished meetings from search. The Library opens a result only
through the user's explicit queue action. The use case owns required transcription, degradable
diarization, idle release, staged-audio rollback, and atomic meeting/cast/transcript installation.
File copy and compensating deletion run at utility priority instead of on the
MainActor. Optional diarizer preparation now occurs once after required
recognition and shares the attribution failure boundary. A missing speaker model
cannot prevent transcript publication; cancellation remains terminal (D532).
The summary is a durable post-capture job committed with the transcript (D64), so
the queue row reads **Ready** while the meeting shows **Processing on this Mac**
until it is written. Each settled import, the end of a drain and restoring a
deleted meeting wake the post-capture worker. A file whose model is refused
because of a recording returns to waiting with its attempts and stops the drain;
`resumeHeldImports` wakes it when the recording or the MLX use ends. Audio
selection now uses the durable queue described below. A single `.portavoz`
bundle still uses its existing progress and automatic result navigation.

The separate `ProcessAudioImports` use case can consume admitted durable imports
without presentation ownership. It claims a fresh owner per attempt, copies or
verifies the retained source before creating model capabilities, and runs
`ImportMeeting` with owned adapters, dating the meeting from the imported
file's `sourceModifiedAt` (`ImportMeetingRequest.recordedAt`) as the recording's
end, so it starts that date minus the audio duration. Empty or zero-duration
recordings are owed no summary. Lease heartbeat and execution are structured
children; a transient store error during a heartbeat is retried at the next
beat instead of ending a healthy attempt. Explicit cancellation rejects late output, while process interruption
awaits uncancelled storage cleanup and returns work to pending. A failed source
does not prepare models; a failed transcription keeps copied audio for retry and
does not prevent the next queued file from running. Trashing a meeting while
its import runs stops that attempt at the next heartbeat and returns it to
pending without spending a retry; restoring the meeting resumes it. The app owns a shared supervisor for this worker, starts it after recording
recovery, coalesces admissions and explicit retries, and wakes once for a future
lease expiry. Closing the queue or a Library window does not cancel admitted
work. Acquisition holds a native content-free lock through
fresh ownership validation, reclamation of the admission's exact unpublished
stage and publication. A busy native writer produces a distinct failure even if
its database lease has expired. Admission reserves the meeting-relative audio
location just like recording reservation, making even unpublished staging
visible to the existing purge flow. Purge and restore share native exclusion;
purge reads the current tombstone and automatic expiry rechecks the cutoff.
The lock uses the root sampled when the purge is composed; removal re-reads
the composed `recordingsLocation` on each call. Failed lock acquisition
leaves the row intact. An admitted filesystem-removal failure, such as a
symlinked `Audio/` folder, an `Audio/` path that cannot be inspected, or
audio not found while the custom recordings folder is unplugged, also keeps the tombstone: the meeting stays in
Recently deleted and the Library shows *Some audio files could not be removed,
so the meeting stayed in Recently deleted.* Library mutation errors render outside the selectable List and remain until
dismissed or another mutation starts.

The picker admits multiple audio files; drop admits every matching audio URL,
not only the first. Both offer only the `AudioImportFormats` catalog that
playback resolves, and admission rejects any other format with a localized
message before anything is queued. Mixed/multiple meeting bundles reject without partial
admission. Audio selection opens the import queue rather than waiting for ASR
or stealing navigation on completion. The queue projects twenty rows at a time,
puts unfinished work first, excludes trash, uses stable meeting identifiers,
and exposes Cancel, Retry, Open, paging and close controls. Current attempt
phases are observational; no total progress percentage is invented. A failed
file cannot suppress another file's result. Readiness and both paging controls
use the same English/Spanish catalog as the rest of the queue. Original files remain read-only.
Moving the recordings root rejects while an admission/drain/pending job exists;
the model prevents a new selection from racing the subsequent root change.

Slice 2G moves quality re-passes through `ApplicationKit.RefineMeeting` and
`ApplyRefinedMeeting`. `AppServices` composes private audio, preference,
processor, Store, and Apuntador adapters; `RefineService` retains only
per-meeting presentation/task state, explicit cancellation, and run-identity
fencing. D65 freezes the selected Whisper descriptor for that use-case
instance and supplies each non-silent channel with exact local content
evidence. One composite successful transcript run stays inside the review
draft until Apply commits it with accepted language, cast, transcript, segment
links, and next revision. A stale/discarded draft writes no success; a begun
failed/cancelled attempt is standalone best-effort diagnostics. Summaries remain
immutable and Apuntador refresh is post-commit optional work. D66 passes the
accepted revision into that refresh, accumulates successful card/run artifacts
and terminal attempts, stores current failed/cancelled attempts best effort,
and atomically replaces cards plus links only for a complete pass. An incomplete
pass keeps the prior cards, and a card persistence failure still cannot fail the
accepted transcript (D47/D65/D66).

D73 narrows the private processor adapter without changing that application
contract. `prepare` loads only the selected verified Whisper runtime. After
all required channel transcription succeeds, `diarize` joins or starts only
the pyannote task. ApplicationKit already treats that stage as degradable, so
an unavailable diarizer yields a reviewable unattributed draft rather than a
failed quality pass. The same per-capability coordinator keeps external-audio
Import independent from Parakeet and keeps durable transcript recovery
independent from pyannote.

D160 makes that runtime ownership explicit. Refine and Import retain the exact
engine returned during preparation together with a residency use lease, use it
for every channel, and end the lease at the application-owned release hook.
Neither workflow reads `AppServices.whisper` after an asynchronous boundary.

D67 makes app composition explicit for the first migrated egress vertical.
`RecordingController` and `CompanionRefresh` each inject IntegrationsKit's
`URLSessionDataEgressGateway` when assembling the optional Apuntador client.
The client exists only when endpoint/model/Keychain key and the persisted
Apuntador opt-in are present. Production generation supplies its source
`MeetingID`; the adapter validates content-free operation, an HTTP(S)-only exact
destination, conservative local-device/remote scope, question-only
classification, consent, and provider/model disclosure before URLSession. No
SwiftUI control or visible fallback changed.

D68 applies the same composition rule to every app-owned OpenAI-compatible
summary path. Meeting Detail regeneration and the durable post-capture worker,
which also writes import summaries, construct Ollama providers only with an injected
`URLSessionDataEgressGateway` and persisted summary-engine Settings consent.
Each provider receives the real source `MeetingID`; the adapter validates full
summary-material classification, exact provider/model/destination, conservative
local/remote scope, and a non-empty POST before transport. Ollama summary calls
therefore cross the policy point as `local-device`, while health/model discovery
remains direct because it carries no meeting content.

D69 moves Meeting Detail's secret-Gist publication through the same composition
point. The view still requires the existing explicit off-device confirmation,
then constructs `GistPublisher` with `URLSessionDataEgressGateway` and passes the
selected meeting's real identity. The publisher declares the complete exported
meeting document, GitHub Gist destination, and explicit Gist consent before the
adapter can send. Request shape, secret-by-default behavior, response parsing,
and user-visible failure presentation remain unchanged. GitHub/Linear issue
publishing is CLI-only today and follows the parallel contract in spec 07.

D75 makes `AppServices.dataEgressGateway` the single store-receipted production
adapter for Apuntador, summaries, and Gist publication. The Store records the
validated content-free attempt before URLSession; a recorder error fails the
operation before transport. Meeting Detail receives a fourth independently
merged receipt stream and shows a compact right-rail card. Complete new history
without remote attempts or acknowledged sync reads “No remote service used”; an upgraded legacy
meeting shows the tracking start date; any remote attempt shows purpose, host,
and time plus the conservative warning that content may have left the Mac.
D115 adds the orthogonal journal disclosure: once iCloud acknowledges any text
generation, the headline becomes “No third-party service used” when applicable
and `detail-privacy-receipt-sync` states that the meeting's text was encrypted
on the Mac before it was stored in the user's private iCloud database only when
`syncEncryption == .clientEncrypted`; `.unencryptedAsset` and `.unknown` use the
neutral copy “Stored in your private iCloud database.” in both text and
accessibility value (D744). The copy remains disclosed after later edits or
pause. It never says end-to-end because that depends on the user's Advanced Data
Protection setting. Accessibility boundaries are `detail-privacy-receipt`,
`detail-privacy-receipt-sync`, and `privacy-remote-event-<index>`. Settings ›
iCloud sync counts synced meetings this version cannot read and those that
could not be downloaded or decoded in `settings-sync-status-detail`; only the
second kind offers Retry now. Both counts show only while sync is on and the
iCloud account is available. English and Spanish catalog entries preserve the same evidence
meaning. The sync element exposes its localized status as the accessibility
label and the complete disclosure as its value, so assistive technology
receives the same evidence as the visual card.

**Model credits (D570).** The credits section of Data & privacy lists
`ModelCatalog.credits`: each model the app can download, with its original
creator, its license and a link to the pinned repository Portavoz downloads it
from, derived from the descriptor (`ModelDescriptor.sourcePage`), so the link
cannot drift from the pin (`settings-model-credit-<descriptor id>` and its `-license` line). Names and licenses are data and are
not translated. A unit test compares the credits with the whole catalog minus
explicit research-only exclusions, so a new downloadable pin cannot ship
without attribution.

D76/D123 compose one `ExportSupportDiagnostics` use case above StorageKit's atomic
support projection. `AppServices` contributes app/build/OS identity and
readiness for Parakeet, pyannote, Whisper, Foundation Models, MLX, and Ollama;
it contributes no endpoint, model secret, Keychain value, or meeting content.
Format 2 also carries current per-channel codec/health/duration/size/signal
shape and aggregate transcript channel/attribution counts. Neither layer reads
audio paths, checksums, text, speaker identities, or timestamps for that shape.
Settings → Data & privacy exposes the explicit `settings-export-diagnostics`
action, writes the returned JSON through `NSSavePanel`, and confirms that the
file remains on the Mac unless the user chooses to share it. The app never
uploads the report. A deterministic temp-store destination lets XCUITest prove
the file was created and contains no seeded transcript.

The same slice adds processing as Meeting Detail's fifth independent update.
The top of the right rail distinguishes pending/running local recovery,
exhausted durable jobs, and a `needsAttention` shell without a job. Exhausted work exposes one
`detail-retry-processing` action through the route-owned model; retry preserves
the job's identity/idempotency/input evidence and then kicks the normal worker.
A recoverable audio shell instead offers Refine, while a shell without audio
routes to support diagnostics. `OSSignposter` wraps durable execution with
job-kind, attempt, and outcome metadata only; it never records meeting/job IDs,
paths, provider secrets, or transcript material.

NOTES-001 adds the user's notes as Meeting Detail's sixth independent update.
`observeMeetingReviewNotes` projects the raw `contextItem` rows plus the
optional enhanced document over its own tracked regions, so a notes failure
degrades only the "My notes" section and never the transcript root. The
section renders the raw timestamped notes until an enhanced document exists,
then the document itself (`MarkdownText`, the user's words in bold per D135);
the header offers `detail-enhance-notes` — a language menu (plus the
alternative engine when one is truly available) that submits one
`EnhanceMeetingNotesRequest` through `services.enhanceMeetingNotes`, mirroring
regeneration's setup-issue mapping and reporting `.unchanged`/`.noNotes`
honestly inline. Generation stays view-side like summary regeneration; the raw
notes are never modified.

Native App Intents (D139/D324/D325): Start and Stop foreground the exact bundle
that owns the action and publish buffered process-local requests consumed by
`PortavozAppDelegate`; neither reopens the public `portavoz://record` adapter
through LaunchServices. On macOS 26+ both use immediate foreground modes; the
documented compatibility property preserves foreground behavior on the macOS
14.4/15 deployment range. Portavoz publishes no `AppShortcutsProvider` on
macOS: the unsupported automatic shortcut duplicated the raw action in the
picker, while reliable Spotlight and Siri invocation already comes from a
user-created Shortcut. The metadata Xcode would extract during its build is
produced out of band by
`scripts/build-appintents-metadata.sh` — a standalone compile of the SDK-only
`PortavozAppIntents.swift` under the shipping module name, then
`appintentsmetadataprocessor`, then `Metadata.appintents` into
`Contents/Resources` — and `make-app.sh` fails rather than ship without exactly
five native actions, three entities, three queries, or without the deliberate
absence of automatic App Shortcuts.
The intents file's SDK-only import diet is pinned by
`ArchitectureDependencyTests`, because a project import would break the
release pipeline at packaging time instead of test time.

D325 adds meeting, canonical-person, and confirmed-commitment `AppEntity`
snapshots with bounded string queries. `AppServices` installs their standard
`AppDependencyManager` catalog only after the database opens; queries that
arrive during the off-main open wait up to 10 seconds in
`PortavozAppEntityCatalogLaunch` and fail immediately on a failed open. Every open action
revalidates its identity and uses one latest-wins process route: meeting opens
Detail, person opens a visible reversible canonical-owner Radar focus, and
commitment opens only the exact live Radar item. Exact focus temporarily
overrides stale window filters; **Show all** restores them. Malformed/missing
identity and read failure take one explicit Library/Radar recovery route.
This slice does not publish entity-native Core Spotlight records; the protected
Spotlight index owns that publication.

D77 keeps recording lifecycle error identity stable until presentation. Core's
`FailureCategory` and `CodedFailure` define the small shared taxonomy;
`ApplicationKit.StartRecordingFailure` and `StopRecordingFailure` classify the
exact workflow stage without transporting a dependency-localized description.
`RecordingController` maps each typed case to localized copy plus one recovery:
retry, return to the Library when durable audio exists, or open Data & privacy for
local support diagnostics when state is uncertain. `RecordingView` shows the
stable code as selectable “Error reference” text and exposes identifiers for
the failure, reference, retry, Library, diagnostics, and Back controls. The
`-simulate-recording-start-failure` fixture is accepted only with
`-use-temp-store`, so production launches cannot synthesize a failure.

Slice 2H moves durable Stop policy through `ApplicationKit.StopRecording`.
`RecordingController` still flushes `RecordingSession`, closes live feeds, and
maps typed outcomes into the same navigation/failure phases. The use case owns
publication/reservation reconciliation, provisional attribution and language,
transcript/no-audio recovery, atomic captured snapshot plus exact first-job
admission, worker kick, and recording-engine release through private filesystem
and lifecycle adapters plus `MeetingStore`. The durable worker still owns
diarization, optional summary, and terminal-aware Shortcut timing. At that
slice, recording start and launch recovery remained later extractions. D66 adds
retained successful Apuntador artifacts and terminal attempts completed before
Stop to the same captured snapshot; dismissed/deduplicated/no-card work creates
no orphaned success (D48/D66).

Slice 2I moves start policy through `ApplicationKit.StartRecording`.
`AppServices` composes private preference, filesystem, Store, and capture
runtime adapters. The use case owns once-sampled preferences, title/sequence,
atomic pre-source shell/asset reservation, source-start invocation,
staging/published evidence reconciliation, guarded discard or
`needsAttention`, and failure-time release. The private runtime owns preferred
mic fallback, call-safe raw input warm-up, meeting-app/global process-tap selection, concrete
`RecordingSession`, direct per-channel live Parakeet streams, and one
recording-scoped voiceprint future. `RecordingController` receives only live
callbacks and an opaque active session; it retains visual state, caption
filtering, live diarization, rolling summary, exact localized result mapping,
session Stop, and synchronous mic mute. Launch recovery remains the next Band
2 extraction (D49).

Slice 2K moves `.portavoz` import through
`ApplicationKit.ImportMeetingBundle`. `AppServices` invokes one use case,
requests Spotlight reconciliation only after success, and returns the fresh ID;
Library and app-delegate callers preserve their existing navigation order.
The private document adapter reads, decodes, and remaps through IntegrationsKit
on a detached utility task. Before files are created, ApplicationKit accepts
only unique canonical system/microphone attachments and the closed extensions
in `MeetingAudioLayout.channelExtensions`, clears any incoming machine-local
directory, and coordinates a staged audio directory with one full Store commit. The private file adapter
constructs only `Audio/<fresh-id>/<channel>.<extension>`, cleans partial writes,
and compensates a persistence failure without masking it. No interactive UI
control or localized copy changed (D51).

Slice 2L moves `.portavoz` export through
`ApplicationKit.ExportMeetingBundle`. Meeting Detail now submits only the
meeting ID and audio opt-in, then maps returned bytes to its existing
`ExportDocument`. The use case owns a read-consistent aggregate, clears the
machine-local path, and assembles a format-neutral document. Private app
adapters resolve the configured/fallback recordings root, load only available
system/microphone channels in that same extension catalog, and map to IntegrationsKit format v1.
Complete audio reads and JSON/base64 encoding run in detached utility tasks.
The native file exporter, title-based filename, UTI, dismissal state, and
localized failure alert are unchanged (D52).

Slice 2M gives each `ContentView` window one `@MainActor` `@Observable`
`LibraryModel`. Its private-write value `State` snapshot plus enum
`Action`/`Effect` contracts own complete/empty/degraded/failed loading, version-
fenced reloads, debounced and query-fenced FTS, meetings/voice strips/open items,
rename and mutation outcomes, trash, import progress/errors, calendar agenda,
on-demand briefs, and navigation effects. `LibraryView` and `TrashSection`
render the snapshot, retain native AppKit panels and SwiftUI presentation, and
send actions instead of invoking Store, lifecycle, import, or EventKit-backed
services. `ContentView` creates a fresh model per `WindowGroup` instance, so
transient search/rename/import state is not global. The sidebar's native List
binds only to meeting routes: transient `nil` writes and non-meeting routes are
ignored, while tagged meeting/search rows retain native selection and deletion
updates the broader route explicitly. This keeps Meeting Detail, Ask, Insights,
and Recording stable through feedback writes and independent Library refreshes
without sacrificing native sidebar selection during row rebuilds.

Slice 2N replaces the temporary Library read seam. ApplicationKit defines the
storage-independent meeting-row/voice-mix, open-item, trash, search, section,
and update types consumed by `LibraryModel`; the model and Library views no
longer import StorageKit. `AppServices+Library` maps and merges independent
Store observations for meeting rows/voice mix, open items, and trash, while
active FTS remains its own debounced query stream. A failed section preserves
the most recent healthy data and degrades the load phase without stopping the
other observations. Search continues to fence stale queries and now also
updates while the same query remains active. Library no longer reads
`libraryVersion`; at that slice mutation adapters still incremented it for
Meeting Detail, Insights, and Spotlight until those consumers migrated. D85
later removed the counter after Spotlight gained its process owner. No
visible control, navigation behavior, or localized copy changed (D54).

Slice 2O moves the deterministic meeting-review policy cluster into
ApplicationKit. `ChapterExtractor`, `PlaybackRanges`, `SummarySections`, and
`VoiceHue` retain their exact public APIs and algorithms; Meeting Detail,
Insights, recording captions, and `PVDesign` now consume them through the
inward application boundary. The move adds no capability dependency, schema,
control, or localized copy. Eighteen direct policy tests plus a source-ownership
and consumer-import architecture rule guard the boundary (D55).

Slice 2P moves the deterministic Insights read-policy cluster into
ApplicationKit. `InsightsScope`, `LibraryStats`, and `InsightsFindings` retain
their exact public APIs and calculations; `InsightsView` now imports only the
inward boundary for those decisions. Store-backed facts, voice balance, and the
then-existing broad refresh were unchanged. Twenty-one direct policy tests,
a source-ownership/import architecture rule, and the retained heatmap screenshot
guard behavior and the visible dashboard (D56).

Slice 2Q completes the local product-policy move. ApplicationKit owns
`BriefRelevance`, `ReminderPolicy`, and `MirrorStats`; PortavozCore owns the
calendar-neutral `UpcomingEvent`; and IntegrationsKit retains EventKit access
and mapping plus RAG/external adapters. Brief ranking and visible reasons,
lead-window/session-deduplicated reminders, and the mirror's qualification plus
bilingual factual synthesis are unchanged. Fourteen direct policy tests and an
eighteenth architecture rule guard the split. The disposable UI fixture can
mark the seed as freshly recorded, opt into the mirror, assert `mirror-card`,
and retain app-window evidence without capture hardware or user data (D57).

Slice 2R gives Insights one per-window read owner. `ContentView` stores an
`@MainActor @Observable InsightsModel`; `InsightsView` receives that model and
restarts its observation only when the selected `InsightsScope` changes. The
model samples one reference date, merges meetings, participant/commitment
facts, voice balance, and scope-bounded finding updates, rejects stale
observation IDs, preserves healthy sections after a source failure, and
computes one storage-independent `InsightsReadModel`. `AppServices+Insights`
maps the four Store streams at composition. The view no longer imports
StorageKit, calls `services.store`, or reads `libraryVersion`; Meeting Detail
and Spotlight retained the broad compatibility counter at that slice (D58),
before D59 and D85 removed the final consumers.

Slice 2S gives each selected meeting one read owner. `MeetingDetailView` owns
an `@MainActor @Observable MeetingDetailModel` for the route identity and
renders one storage-independent `MeetingReviewReadModel`. The model merges
independent transcript/cast, newest cross-recipe summary/action-item, Apuntador,
privacy-receipt, and durable-processing streams; distinguishes missing from failed state; rejects stale
observation instances; and preserves healthy sections after a partial failure.
`AppServices+MeetingDetail` maps the five StorageKit streams at composition.
The view no longer performs sequential detail/Apuntador/summary reads or keys
its task to `libraryVersion`; player loading, two-column review, chapters,
newest summary, exports, and visible errors remain unchanged. Accepted Refine
regenerates from the accepted draft's speakers/segments, avoiding a race with
observation delivery (D59).

Slice 2T routes Meeting Detail persistence through the same route-owned model.
Explicit actions/effects cover title and speaker rename, name/voice suggestion
acceptance, action-item completion, Apuntador removal, meeting deletion, and
searchable-content changes. `AppServices+MeetingDetail` adapts Store, the
ApplicationKit lifecycle use case, and the Spotlight reconciliation request;
`MeetingDetailView` reaches none of them directly. The model preserves silent
best-effort operations, visible manual-rename/Apuntador errors, explicit
remember-voice consent, and delete navigation. Scoped observations, not
optimistic duplicate arrays, return post-write state. The adapter maps the
stale-refine persistence error before presentation. The remaining playback
path helpers later moved behind the D112 application audio workflows. SwiftUI
no longer imports StorageKit or AudioPlaybackKit for Meeting Detail playback,
compression, or clip export. Voice-memory extraction uses its separate app
adapter and application workflow (D105).

Band 6C3 applies the same scoped-state rule to the resident menu-bar scene.
`MenuBarContent` owns one `@MainActor @Observable MenuBarModel` and renders only
its private-write value snapshot. ApplicationKit defines recent-meeting,
pending-count, section, and update contracts without StorageKit. A private app
adapter merges a three-row live-meeting observation with the independently
scoped latest-open-item observation and keeps `CalendarAttendeeSource` outside
SwiftUI. Meeting-root writes refresh recents; latest-summary/action completion
refreshes pending badges; delete/restore remains live-rooted. If either query
fails, the other section and its last healthy state remain visible. The panel's
record/ask commands, no-prompt calendar rule, ordering, relative dates,
launch-at-login control, and layout are unchanged (D98).

Band 5F keeps Apuntador provenance inside that scoped read model without
conflating the question with the answer. Each evidenced card renders one
localized **Question source** control and zero or more ordered **Answer
sources**. The former identifies the exact transcript turn that produced the
question or directed ping; the latter appears only for context answers and
follows exact local-RAG citations. Selecting either role focuses the cited
transcript row and seeks the shared player without autoplay. Stale or
physically unavailable evidence remains explicit instead of navigating to a
nearby guess. Stable card/role/index accessibility identifiers make both paths
deterministic under XCUITest (D91).

**Idle release (Jul 2026)**: engines do NOT stay resident forever. Generation pattern (new use cancels scheduled release): `scheduleWhisperRelease()` (120 s after refine/import; Whisper weighs 1.6 GB) and `scheduleRecordingEnginesRelease()` (600 s after stop/refine/import; doesn't trigger if refine is running or a speech-model load is in flight). `ApplicationKit.RefineMeeting` schedules both policies on every success, failure, or cancellation after model ownership begins; its processor and Import end their pinned Whisper use leases before arming the timer. `ApplicationKit.StartRecording` schedules the recording-engine policy after every failed mic/channel/reservation/source-start attempt, while a successful audio-first start either transfers a resident live-speech lease to the attacher or starts one shared cold load after capture is active; `ApplicationKit.StopRecording` schedules the policy after every accepted Stop request outcome without waiting for that load, and the recovery worker refreshes it after publishing. `AppServices+MLXModels` does the same with the AppServices-owned Qwen3.5 runtime (2.4 GB resident measured) at 120 s. An MLX acquisition that arrives while an accepted release is still in flight waits for that release and then loads cold, instead of failing on the releasing ledger state; a caller cancelled during that wait starts no load. Consumers NEVER trust a shared reference after a long await: durable first-pass recovery, onboarding, and benchmark work hold the exact live-speech lease they acquired; Refine and Import hold their exact Whisper lease; durable attribution and Import still request the degradable diarizer through its current owner. A cold live-speech load that completes after Stop cannot attach to the inactive session and immediately finishes its lease. Note measurement (bench by phases): CoreML weights are file-backed and macOS reclaims them only when no longer used — post-stop footprint drops to ~160 MB without help; explicit release guarantees floor (~140 MB) and releases non-purgeable state.

## UI language policy (Sep 2026, D536)

User-facing strings name what the user does, not how Portavoz is built. The
catalog keys are the English source text; `Tests/Tooling/test_ui_copy_policy.py`
runs in repository hygiene and rejects "evidence", "receipt", "provenance",
"authority", "boundary", "admitted", "honest", "100%", "pull-only", "cited
captions", "integrity-verified" and the "nothing leaves" / "local-first"
disclaimer variants in English keys and their Spanish equivalents, requires
every `.help(...)` tooltip to stay at or under 90 characters, and requires the
single privacy phrase "On your Mac" to exist while the old disclaimer variants
do not. The in-meeting assistant is "Apuntador" in both languages; the Skills
category and its proposals are "Automations" / "Automatizaciones"; transcript
Refine is presented as "Improve"; clear playback as "Reduce echo"; note
enhancement as "Tidy up". Architecture ratchets that pin control labels
(`ArchitectureDependencyTests+SkillsAndIntegrations`, `+CaptureAndLive`) and
the meeting-detail interaction contract snapshot follow the same wording.

Icons follow the same rule: `PVSymbol` in `Sources/PortavozDesignKit/PVDesign.swift`
declares one SF Symbol per concept (today, ask, insights, radar, apuntador,
generate, proactive, automations, intelligence, privacy, success, warning,
error, retry, history, record, stop) and views reference the concept, never
the glyph. `sparkles` appears only in `ChipLabel`, where it marks generated
content; the retired glyphs (`sun.max`, `scope`, `lock.fill`,
`wand.and.stars.inverse`, `sparkle`, `questionmark.bubble`, `stop.circle.fill`,
the `exclamationmark.triangle` and `arrow.triangle.2.circlepath` families, and
so on) exist only as `PVSymbol` values.
`ArchitectureDependencyTests+AppComposition.testSymbolsAreDeclaredOncePerConcept`
keeps both facts true.

Every state's look comes from `PVStatus` in `PVDesign.swift` (D685): a tone
(done in green, attention in ink, active in ink, quiet in ink 3) and a glyph.
Each domain state names its status once in `PVStatus+Domains.swift`
(skill receipts and their events, privacy receipts, semantic search, meeting
sync, background work, system-audio health, recording notices, Radar activity),
and `PVStatusIcon` and `PVStatusLabel` draw a glyph, or a title and glyph, in its
tint; `PVDesign.ok` is read only there. Work under way is ink
wherever it shows; idle background work is ink 3 even after a success.
Severity is encoded in the glyph, not only in colour: `PVSymbol.warning`
(open circle, orange) marks recoverable states such as a stalled system-audio
tap, a low microphone or open to-dos; `PVSymbol.error` (filled triangle, red)
marks failures such as the recording failure screen, a failed live transcript
or a failed automation; `PVSymbol.success` marks recovered and completed
states. Tooltips start with the verb that names what the control does ("Recap
the last few minutes", "Shrink to a floating mini panel"), never with a
disclaimer. Primary actions on the recording failure screen and its banners
carry an icon (`PVSymbol.retry`, Library, diagnostics, download) next to the
verb, and the Today ask chips carry the Ask symbol.

## First-run setup (Sep 2026, D536)

`OnboardingView` runs six steps in a sheet 520 pt wide and as tall as the step (at most 620 pt, D685): the live first listen, whose caption keeps its latest two lines in room reserved for them so the sheet does not grow as you speak;
**During the meeting** (`onboarding-during-meeting`), which introduces
Apuntador (with the real opt-in switch, `onboarding-apuntador-toggle`, bound
to the recording controller), Radar and Automations in one line each plus one
example card (`onboarding-example-card`) drawn like a live Apuntador card;
permissions; on-device models; and the optional voice enrollment.
Skip stays available on every step (`onboarding-skip`).

## Ask and Radar layout (Sep 2026, D536)

Superseded for the answer page by D678 below; the Radar half still holds.
The By person and By topic surfaces keep their segmented picker, now in the
title bar. Commitment Radar shows the reminders
state as one chip in the header (`commitment-reminder-card`, with the same
enable/retry/settings controls), drops the "Showing N of M" line in favour of a
single hint when more rows exist, and moves each commitment's full sources and
history behind a popover (`commitment-radar-details-<id>`) while the first
source stays visible on the card.

### Ask answer page (Nov 2026, D678)

The title bar reads "Ask" with the Ask / By person / By topic tabs
(`ask-surface-*`) on its trailing edge. Answers read as a page in one centred
900 pt column; the composer stays at its foot: follow-up chips
(`ask-follow-ups`, `ask-follow-up-<n>`, "Follow up"), then whatever the chosen
source still needs (the meeting menu, the Web address, consent and disclosure,
the Notes boundary, and the Library boundary until the first Library answer), then one
raised field with the Library / Meeting / Notes / Web chips
(`ask-source-*`) and a round send button (`ask-submit`). The placeholder turns
to "Ask a follow-up…" once there is an answer.

Each exchange leads with "You asked · 3:16 PM", the source when it is not the
Library, and "answered on your Mac · 1.8 s" (`ask-question-<id>-receipt`),
then the question in Fraunces 36 (`ask-question-<id>`). The answer sits on
the green tint (`ask-answer-<id>`) with each `[n]` drawn as the filled number
of its row; VoiceOver reads each mark as its number. Its foot says what a generated
answer drew from ("Portavoz · from 3 voices in 2 meetings",
`ask-generated-from-<id>`) beside "N open commitment(s)", which opens Radar on
that commitment (`ask-open-commitments-<id>`), and Copy as Markdown, which
leads each citation with who said it (`ask-copy-markdown-<id>`).

"Who said it" (`ask-evidence-<id>`) has one row per meeting citation in
marker order (`ask-evidence-<id>-<n>`): the number, the voice (`-speaker`,
ink name beside its dot; "Unknown speaker" with an open grey dot when nobody
is heard saying it; blank until the evidence read lands), the quote in serif
italic, "meeting · day · 02:18" (`-meeting`), the meeting's strip dimmed with
an ink mark at the moment, and Play moment (`-play`, which seeks the meeting).
Below 640 pt of column the row stacks the quote under the voice and the strip
under the quote. Notes and Web answers keep their own source chips
(`ask-note-citation-`, `ask-web-citation-`).

## Portavoz Pro entitlement (D9, D708)

`ProEntitlementModel` wraps `PortavozCore.ProEntitlementService` and is the app's
only `ProAccessGate`. `AskModel`, `CommandPaletteModel` and `RecordingController`
hold it weakly and ask it, so every control that reaches a Pro feature goes
through the same check:

- `checkAccess(to:meetingID:)` spends a taste slot: the meeting's during a
  recording, or the calendar day's (`ProEntitlementPolicy.dailyTasteKey`) for
  use outside a meeting, such as a library or palette question. A meeting or
  day already counted is not counted again. A refusal opens the paywall.
- `checkChoice(of:)` only reads. Navigation (the By person / By topic
  surfaces), the Add structure sheet, onboarding and Settings toggles use it;
  Settings passes its own paywall host so a refusal opens over Settings.
- `MarkdownVaultAutoSyncModel`, `MCPLiveWindowModel` and `MeetingSyncModel`
  spend the day's slot when vault sync, the MCP live window or iCloud sync is
  turned on, and vault sync again on Sync now. `MeetingSyncModel` checks
  `checkChoice(of: .crossMacSync)` first and consumes `checkAccess(to: .crossMacSync, meetingID: nil)`
  only once `client.enable()` reports `status.isEnabled == true` (rolling back
  with `client.pause()` if a concurrent consumer exhausted the last slot while
  enabling), so a Mac where iCloud sync could not be turned on never spends a taste slot. Sync that
  turns on and then fails its first cycle does spend it, because it stays on and retries.
  Similarly, `RecordingCatchUpModel` and `RecordingNextQuestionModel` verify
  engine availability and non-empty captions before spending a Pro taste slot.
  Their `enforcePro()` and the automatic vault pass after a recording ask `allowsFeatureLeftOn(_:)`, which
  only reads (D712): it runs after launch sync starts and through
  `onPlanChanged`, which fires once the license is first read and whenever Pro
  ends (revalidation, deactivation, or the early-user floor ending); a refusal
  turns the feature off or pauses sync without opening the paywall.
- A refused palette question hides the floating palette and opens the main
  window, which hosts the `.mainWindow` paywall.
- `RecordingController` asks for Apuntador (`companionEnabled`, catch-up,
  suggested question, interview and proactive assists) and for translation
  (`translationTarget`, including a language-switch suggestion). When a
  recording starts, `enforceProFeaturesForNewMeeting()` asks
  `admitsFeatureLeftOn(_:meetingID:)` for a preference left on: it spends the
  new meeting's taste slot without showing the paywall over the starting
  capture, and turns the preference off if refused. The recording's status
  strip then names what was turned off once (`recording-pro-turned-off`,
  dismissed with `recording-pro-turned-off-dismiss`); a disposable launch with
  `-require-pro-license -seed-pro-taste-used` starts with the taste used.
- Meeting Detail gates `.automaticRecipes`: New structure… checks the choice,
  and a structure the user picks spends the meeting's slot and may show the
  paywall. A regeneration nobody asked for (after Refine, a new level or
  language) keeps a custom structure only when `admitsFeatureLeftOn` admits it,
  and otherwise falls back to `Recipe.general` without the paywall
  (`RegenerationRecipe`).
- Ask gates only the `.library` source and the By person / By topic surfaces;
  one meeting, notes and web Ask never ask.

`ProPlanStatus` is `.unlockedBuild` when the bundle has no Polar pins (no taste,
no license UI), `.unread` until the Keychain is first read (access stays
allowed without spending taste, Settings shows "Checking your license…", and
the read is retried every 30 seconds instead of every 6 hours), `.pro`,
`.offlineGraceExpired` (30 days without a check, or a clock set more than
24 hours before the last check), `.renewalRequired` (the key's
`expiresAt` is before `PortavozBuildReleaseDate`, or before now when the plist
lacks it), or `.free`. Polar's expired-key 404 carries no date, so a record
keeps the expiry it already had; with none it gets
`LicenseActivationRecord.unknownExpiry`, which covers no build. Re-entering the
same expired key keeps its recorded expiry; another key with no known expiry is
not reclaimed. Polar refusing to activate an expired key is reported as
`keyExpired`; an activation Polar grants with a past expiry is kept, and the
build date decides. Deactivating a Mac whose updates ended warns that Polar may
not activate the key again. A timeout, dropped connection or undecodable 2xx
on activation reports `activationOutcomeUnknown` and points to Polar's
customer portal, since Polar has no key-only lookup of an activation by label. Settings › Pro shows "Updates included until" for a key
with an expiry; on `.renewalRequired` it offers Renew (`settings-pro-renew`) and
the key field, and the paywall shows `paywall-renewal-notice`. The paywall price
comes from `ProPricing`: $49 with the struck $69 (`paywall-regular-price`) until
2027-03-16T12:00:00Z, then $69. UI tests stand in for a licensed build with
`-require-pro-license` and seed `-seed-overdue-license` or `-seed-renewal-license`
under the temporary store.

**Early-user grant (D712).** `ProEntitlementModel.live` asks `EarlyUserGrantRecord`
once per Mac: a meeting library whose file was created before
`ProEntitlementPolicy.proFirstReleased` (2026-12-17T19:21:57Z, when v2.5.0 was
published, `qualifiesAsEarlyUser`) is an early user, and the answer is stored in
`portavoz.proEarlyUserGranted`, so deleting meetings or a later build never
changes it. A stored `false` written before that cutoff correction is
re-evaluated once before `earlyAdopterEnds` (tracked by
`portavoz.proEarlyUserV250CutoffReevaluated`), leaving a missing library date
pending for the next launch and never re-evaluating a stored `true`. A `false`
that becomes `true` first clears the taste spent while on Free. Without a stored,
unrevoked license the plan is `.earlyUserGrant(until:)` until
`ProEntitlementPolicy.earlyAdopterEnds` (`ProPricing` reads the same constant):
every check is `.allowedPro`, no taste is spent, revalidation contacts nobody,
and the paywall never opens. Under a stored license the plan follows it, but
until the cutoff `isPro` and every check stay Pro while it is
`.offlineGraceExpired` or `.renewalRequired`; Settings, Verify, Deactivate and
revalidation are unchanged. At the cutoff the plan is `.free` with the whole
taste, and `onPlanChanged` checks features left on: `keepValidated` wakes at the
cutoff under the grant or its floor, and a plan change noticed by any access
check, including the first surface to see the end, also runs it once. Each of
vault sync, the MCP live window and iCloud sync then asks
`earlyUserGrantEndIsPending(for:)` once its own state is known (the MCP policy
read must succeed), turns itself off without spending taste, and calls
`settleEarlyUserGrantEnd(for:)` only once it is confirmed off
(`portavoz.proEarlyUserGrantEndHandled.<surface>`); a failed or queued write
stays pending for the next check. Turning one back on settles it too. A license
that covers Pro keeps them. Settings › Pro shows "Pro"
with `settings-pro-early-user` ("Pro is included free for early users until
March 15, 2027", the last day formatted in UTC for the app language), keeps the
key field and hides Buy. The main window shows `pro-early-user-notice` once
(`portavoz.proEarlyUserNoticeShown`, recorded when it is dismissed). It waits for
onboarding and any earlier launch notice; once on screen it stays, and
onboarding or a launch notice that resolves later waits for it
(`LaunchSheetOrder`). `pro-early-user-notice-dismiss` closes it.
After the cutoff, without Pro, the same sheet shows `pro-early-user-ended-notice`
once ("Early-user Pro ended on March 15, 2027." and that the three features are
off; `portavoz.proEarlyUserEndedNoticeShown`). A temporary store is granted only
with `-seed-early-user`, or `-seed-early-user-ended`, which starts the licensing
clock at the cutoff, and keeps every answer in memory; a build without Polar
pins never decides.

License checks call only `https://api.polar.sh` (activate, validate, deactivate).
Activation sends the key, organization ID and `Portavoz Mac · XXXX` label;
validation and deactivation send the key, organization ID and activation ID.
`keepValidated` looks every 6 hours, but Polar is called only once 7 days have
passed since the last successful check (and on every look while the clock reads
earlier than that check or the offline grace has lapsed), or on Verify now. A Free user without a
key never contacts Polar.

## Settings layout (Sep 2026, D537; consolidated Nov 2026)

Settings has five categories: General (language, surface appearance, menu bar, calendar reminders,
title template, talk-time mirror), Audio & transcription (microphone, capture
source, call-safe capture, spoken language and live speech engine, Whisper
improvement model, custom vocabulary), Intelligence (summary engine, model
memory, summary language and detail, Apuntador, your voice, remembered voices,
semantic search, custom structures), Automations (suggested actions control
center, post-meeting Shortcut, external providers, GitHub, CLI/MCP), and Data &
privacy (ledger, legacy dictation deletion, iCloud sync, background activity,
settings transfer, diagnostics, backup, recordings folder, local models,
credits). The sidebar lists category icons and titles without visible two-line
subtitles (keeping `subtitleKey` for VoiceOver hints and search), and every
deep link (`pendingSettingsCategory`) resolves to one of the five. The window
resizes between 760×620 and the screen (ideal 900×700)
with a fixed 224-point sidebar. Long explanations live behind
`HowItWorksLink` ("How it works", a popover next to a one-line caption);
Apuntador reports one status with three values, `Apuntador: ready`,
`Apuntador: questions only`, `Apuntador: unavailable`
(`settings-apuntador-status`), followed by one cause line
(`settings-apuntador-status-cause`), never a green check above a failure. The Automations pane lists only the
actions that exist (the "Coming later" list is gone); each row carries its
switch, its disclosure and when it last ran (`settings-skill-<id>-last-run`,
from `SkillControlCenterSnapshot.lastRuns`, one bounded completed plus one
attention read per action outside the history lens, so filters, pagination
and waiting approvals cannot change it; an unavailable read says so instead of
"Never run"), followed by the suggestions
to review, the standing rules and the action history.

## Dictation leaves Portavoz (2.0, D640)

Nothing in the app starts dictation any more. The menu bar has no Dictate, Paste
last, Rewrite selection or owner row; Settings has no dictation sections (the
category is Audio); onboarding has no dictation step (its footer counts five
steps); the Library has no Dictations destination and `Route` has no
`.dictations`; App Intents publish no dictation action. Launch installs no
dictation intent reader, loads no history or statistics, never connects or
starts `DictationOwnershipCoordinator`, and registers no hotkey, push-to-talk,
paste-last or rewrite trigger; the delegate no longer re-arms triggers on
activation. 2.0 deletes the dictation implementation itself: controller, panel,
triggers, delivery, Settings sections, history and statistics UI, selection
rewrite, ownership coordinator, Parakeet Ultra and their UI-test fixtures.
Portable settings drop `dictationLanguage`,
`removeFillers` and `replacements`: export no longer writes them, and import
skips them in a 1.x file while any other unknown key still fails the file as
`unsupportedSetting`. Applying settings waits only for a recording.

`LegacyDictationModel` (on `AppServices`) owns the rows a 1.x library kept,
through `MeetingStore`'s legacy retention facade. `open()` runs once from
`AppLaunchModel` (never in an isolated benchmark): it purges, reads whether rows
remain, and decides the notice; it also observes `NSWorkspace.didWakeNotification`.
The resource governor's return to no capture, where sync and backup maintenance
resume, purges again. A failure is logged under `legacy-dictation` and nothing
is shown. Settings › Data & privacy shows Dictation history
(`settings-legacy-dictation-delete`) while rows remain, with a destructive
confirmation (`settings-legacy-dictation-delete-confirm`) and an inline failure
line (`settings-legacy-dictation-delete-failed`).

`LegacyDictationNotice` decides the one sheet, `DictationMovedNoticeSheet`, a
compact card: Secreteo's copper mark at the leading edge, the ink title
(`dictation-moved-title`) over an ink-3 line, a plain ink-2
`dictation-moved-delete` (with `dictation-moved-delete-confirm`) below the text
while rows remain, and `.pvSecondary` OK (`dictation-moved-dismiss`, Escape) beside the title:
it is due only when rows remain after the purge or the 1.x switch
`globalDictationEnabled` exists in defaults, and only until
`dictationMovedNoticeShown` is set, which happens when the sheet appears or is
dismissed, not when a window claims it. A fresh install never sees it. Main windows register and unregister as
hosts; one that closes before the sheet appears hands it to the next, and a cancelled
claim takes nothing. Row reads are generation-ordered, so a purge's late read cannot
undo a delete. A failed delete shows `dictation-moved-delete-failed` and keeps the
sheet open. Disposable libraries see it only with
`-show-dictation-moved-notice` and never record it; `-seed-legacy-dictation`
adds one stats day through a debug-only StorageKit fixture. The notice has no
download link: the repository names no public Secreteo page yet.

At launch the shipping build (`app.portavoz.mac`, never Dev or a disposable library)
calls `relinquishForRemoval()` once, off the main actor, through
`LegacyDictationOwnershipRelease`, so an ownership 1.x left behind is freed for
Secreteo; busy or failed is logged and nothing ever claims. That release is the
app's only caller of the pinned `DictationOwnership` package, and the Info.plist
keeps declaring `DictationOwnershipProtocol` 1.

## Design system in app (Jul 2026) — tokens + voices B + accent

Font: `docs/design/ds/` (authored in Claude Design, pine project). (1) `PVDesign` (app): Swift mirror of `tokens/*.css` — spacing 12/16/24, radii 8/10/12/14, tints 0.14/0.08, brand amber/violet/slate (palette superseded by D643: ink on paper, amber `#F2B33D`, no violet or slate). When a value changes in the DS, it changes THERE and nowhere else. (2) **Voice B direction ("the color is the voice")**: `VoiceHue.index` (ApplicationKit, pure, FNV-1a — Swift hashValue is randomized by launch and DOESN'T work; 3 tests) assigns stable hue: named by hash of normalized name (same person = same color in all meetings), S-labels by appearance order; `VoicePalette` (app) maps to DS light/dark colors. Applied in: SpeakerPill (Me = solid amber + amber-contrast text; others hue 0.26), MeetingHealth bars (0.85), transcript pills, mic channel of waveform player (amber) and live recording labels. Indigo reserved for interaction (chips ✦, links, selection) — superseded by D643: chrome is ink and ✦ chips ride the green tint; the hue-by-label rule is superseded by D647 (only named voices have a hue). (3) **App accent** (superseded by D643: the AccentColor is ink `#14201E`/`#EEEBE2`, see **Accent** below): `assets/Assets.xcassets/AccentColor` (indigo #5856D6/#5E5CE6) compiled with `xcrun actool` in make-app.sh + `NSAccentColorName` — resolves system-accent debt for multicolor users (macOS gives priority to user who chose explicit color). **DS batch Jul 11 (2nd night — pull 9f11623 + implementation)**: (1) **Icon**: superseded by the three-strand mark (D645) — `PortavozMark` geometry, `scripts/make-icons.sh`, Icon Composer `assets/AppIcon.icon` and the runtime-drawn `MenuBarIcon`. (2) **Chips by evidence** (tokens --chip-* new): ChipLabel.swift (ai/voice/offer) + dynamic light/dark tokens in PVDesign (NSColor(name:dynamicProvider:)) — AI = violet tint + spark ✦ AMBER, voice = cyan + waveform, offer = neutral (superseded by D643/D646: ✦ and voice-match chips use the green tint, offers ink 2 on a neutral tint); applied to suggested title, S→name, voice matches, «Summarize as X?» and voice reminder offer. CONTROLS ✦ (Suggest names) follow indigo — deliberate distinction suggestion≠button (superseded by D646: buttons are ink `PVButtonStyle`). (3) **Settings 2a**: NavigationSplitView with 7 categories (SettingsCategories.swift) + search (.searchable filters by title and keyword bags EN/ES — ES live in catalog because `scripts/check_english_source.mjs` scans strings in code) + banner «100% local» → ledger; LedgerSection = real numbers (du of recordings root in Task.detached, count of meetings, enrolled+recorded voices) + honesty line of what actually goes out. gitHubSection extracted to GitHubSection.swift (file_length 700). (4) **Live lyrics 4a**: captionRow with colored voice pills (hash of label — S1/S2 stable, names = canonical hue), active line .title3, YOUR card in amber (me 0.12 + ring 0.35); FocusedTranscriptView already had fade/shrink/blur cylinder. **DS batch Jul 11 (3rd — pull 35264fb: Settings/Menubar/Dictation.jsx + menu bar implementation + mix)**: (1) **Menu bar 2b**: MenuBarContent rewritten as panel `.menuBarExtraStyle(.window)` (previously flat menu) — status header (mini waveform with amber/red peak when recording + a green local-first/opt-in-transfer policy), quick actions grid (Record red / Ask), next meeting card (only if calendar access — never prompt here) with a "Record" action → route .recording(event), recent with relative dates, footer (Open / Launch at login / Quit). Panel closes only on focus loss (opening window closes it). (2) **Voice mix in sidebar** (kit signature): `MeetingStore.voiceMixes(for:)` (StorageKit) — ONE added query that sums segment durations by (meeting, speaker), normalizes to assigned voice of each meeting and returns ordered slices by talk-time (isMe/displayName/fraction/order); 3 tests (fractions sum to 1 + order, empty input, meeting without attributed speech absent). `VoiceMixBar` under each meeting row colors each slice with `VoicePalette.color(for slice:)` — amber = you, stable hue by name, order for S-labels. Meetings without attributed segments simply don't show bar (honest). Superseded by the voice strip (D649).

**Catch me up (Jul 2026)**: a standing pull control in the recording bar (`recording-catch-up`) on EVERY platform. With the on-device model available it renders a 2-4 bullet recap of the last five minutes of CLOSED captions (`CatchUpPolicy.clip` — window and minimum rows pinned by tests; the growing coalescer row is excluded) via `FoundationModelSummaryProvider.catchUp` at interactive priority with the injection guard; the formatted clip keeps its TAIL when over budget because newest speech wins. Without Apple Intelligence the same button answers with the honest capability explanation ("Catch-up needs Apple Intelligence. Summaries at Stop still work with your configured engine.") — visible and truthful, never a hidden control. The card (`recording-catch-up-panel`) never persists anywhere; dismiss cancels any in-flight generation, and Stop synchronously cancels and clears the ephemeral card before capture crosses the durable boundary.

**Objectives with live check-off (D134, Jul 2026)**: `RecordingObjectivesModel` owns the checklist (`recording-objectives-panel`, add via `recording-objective-field`/`recording-objective-add`); adding trims and de-duplicates case-insensitively, manual toggling is always available and clears the model mark. The AUTOMATIC pass rides the signal-driven live-summary cycle behind the Apuntador opt-in: `ObjectiveCheckPolicy` (pure, tested) clips a 150-second window of closed rows and only runs with pending objectives plus enough conversation; `ObjectiveCheckDetector` (few-shot, `.background`, greedy) returns addressed indexes through a deterministic gate — out-of-range indexes drop, doubt leaves objectives pending, announced-but-not-discussed is explicitly NOT covered, and the model can never uncheck. Each accepted objective change commits a stable-ID `ContextItem.Kind.objective` row ("✓ " prefix + check-off timestamp for covered ones), so the D28 notes block reports coverage to every summary without any schema change. Brief seeding is deferred (the `MeetingBrief` dies at the recording route boundary today).

**Next question + talk balance (D134/D174, Jul 2026)**: `RecordingNextQuestionModel` is the exact catch-up sibling (`recording-next-question` button, `recording-next-question-panel` card): pull-based, `.interactive`, capability-honest, stale-fenced on every exit, dismissed synchronously at Stop; its prompt carries the still-open objectives so a suggestion can steer back to them, and `PromptFactory.nextQuestionInstructions` pins one-or-two grounded questions, no filler. The talk-balance cue (`recording-talk-balance`, next to the mic meter) is `LiveTalkTimePolicy` — pure channel math over closed rows in a five-minute window, no model call, so it does NOT ride the Apuntador opt-in; it evaluates at most 1,024 closed candidates before the time filter, renders only once closed captions exist, and shifts to amber emphasis only past 60 seconds of attributed speech and a two-thirds share, with the exact percentage in accessibility value and help.

**Real DS features (Jul 12 — «construyelas»): chapters + only-my-voice + summary tabs + menu-bar pending.** (1) **Summary tabs** (MeetingDetailView): SummarySections (ApplicationKit, pure, 3 tests) splits markdown by headers `## ` (language-agnostic) → intro + sections with bullet count; tab bar Summary/«Heading·N»/«To-dos·done/total» (active tab indigo filters; superseded by D646: `PVSegmentedControl` raises the selected segment). (2) **✦ Chapters** (chaptersSection): ChapterExtractor (ApplicationKit, pure, 6 tests) derives chapters LOCAL from transcript — boundary by pause ≥10s (with minimum spacing of 120s to avoid over-segmenting spaced seeds) or length ≥300s; label = first real sentence of chapter, with fallback search limited to that same chapter; ≤1 chapter → hidden rail. Rendered after MeetingHealth, click seeks+plays (disabled without audio). (3) **Only my voice** (MeetingPlayer + MeetingPlayerBar): `onlyMyVoice` + `nonVoiceRanges` — time-observer skips non-voice ranges like skipSilence; PlaybackRanges.complement (ApplicationKit, pure, 6 tests) computes complement of .microphone channel ranges within [0,duration] (merge with padding 0.25s); amber-tinted toggle in player bar. (4) **Pending menu bar**: recent shows «✦ N» = openActionItems grouped by meetingID. **2-column layout of detail (Jul 12)** (superseded by D658: a meeting is one scrolling page): DONE. loadedBody: header + speakers + refineStatus full-width, then HStack(alignment:.top) — left VStack (summaryOrGenerate + transcriptSection with player, maxWidth infinity) + `detailRail` right (width 260: MeetingHealthView + chaptersSection + Apuntador persisted). Rail has own scroll and is HIDDEN entirely if no content (doesn't leave 260pt gap). maxWidth of content bumped to 1060. Matches MeetingDetail.jsx from DS.

**Pixel-perfect refinement (Jul 12 — user feedback: app fell short vs DS)**: (1) **Settings** (SettingsSidebar.swift; colours superseded by D643/D646: the indigo→violet selection and the Aurora sidebar are gone, the category list sits on sunk paper with an ink-tint selection): native one-line nav becomes custom — icon + title + single-line subtitle per category (SettingsCategory.subtitle), selection with indigo→violet gradient, own search field and green «Todo local» badge below, over AuroraSidebarBackground. LedgerSection: 3 rows → 4 tiles (allocated audio/live meetings/opt-in network policy/encrypted voices); exact local metrics come from D101 and the network tile makes no synthetic byte claim. (2) **Insights** (InsightsView): Swift Charts bar chart replaced by rhythm HEATMAP — LibraryStats.heatmap[week][day] (pure grid, 2 tests) rendered as 12 columns × 7 rows of day with relative indigo intensity to peak (superseded by D643: ink intensity); meetings tile gains mini-waveform amber + real week-over-week delta. NO «hallazgos ✦» (no engine, no invention). (3) **Library sidebar** (LibraryView): «New recording» = gradient indigo→violet pill + mini-waveform (amber peak) — superseded by D643/D646: an ink `.pvPrimary` button led by the mark; Import/Ask/Insights = 3 vertical icon+label chips grid; search with keycap ⌘K; footer «100% local — nada sale de tu Mac» with green dot. `accessibilityIdentifier` preserved for XCUITest. **Refinement 2 (Jul 12 — DS screenshots): sidebar timeline + indigo selection + buttons under title.** (1) **MeetingDetail**: the 3 action buttons (refine/export/delete) MOVE from `.toolbar` (top-right) to a ROUND BUTTON ROW under title (actionRow/roundButton) — export tinted accent, delete red; matches DS (buttons live with meeting, not window chrome). (2) **Library sidebar timeline**: meetings grouped by recency (meetingGroups: Today/This week/Last week/Earlier, empty buckets dropped) instead of flat «Meetings». (3) **Indigo selection** (superseded by D643: the indigo row background is gone and meeting selection uses native sidebar styling, see the top of this spec): `.tint` does NOT override native sidebar highlight (which follows user's system accent — green on their Mac); solution: `.listRowBackground` with indigo→violet gradient when `route == .meeting(id)` + white text, which beats native highlight. Helpers moved to `extension LibraryView` (type_body_length). Menu bar and detail tabs/chapters/player-chips: DONE (see below).

**Recording 4a (Jul 12; simplified Nov 2026)**: RecordingView restructured to DS mockup. `RecordingToolbar` owns the live command surface and uses `ViewThatFits`: a wide window keeps red dot + single-line 24 pt timer + compact mic meter, then a stable set of controls (Translate ▾, Catch me up), a **More** panel (`recording-more` opens `recording-more-panel`: Proactive and Interview as switches, Suggest a question, Floating mini panel; a popover rather than a menu so caption re-renders cannot close it) and **Stop red** in one row; the 900 pt minimum window switches to two rows, pins Stop beside the timer, and uses icon-only secondary actions instead of clipping or wrapping the clock. Apuntador's on/off control lives exclusively in `RecordingApuntadorStateChip`, and proactive Pause/Resume lives in the proactive panel header so the toolbar never changes button count mid-call. XCUITest reaches the menu items through `recordingMoreItem(_:)`. The component boundary keeps rendering policy separate from `RecordingView`'s session-state composition. The meter publishes at most 20 Hz, and only `RecordingLevelMeterFill` reads it: that view sits in an overlay of the fixed-size track and owns the 0.15 s animation, so a sample repaints the fill (`LevelBarFill`, a shape drawn as a fraction of its bounds) without re-measuring the bar. The same rule keeps the rest of the bar out of `ViewThatFits` measurement, which rebuilds both variants and their AppKit controls on every layout change inside them: the pulsing dot and clock tick in a `TimelineView` that `RecordingElapsedClock` hosts in an overlay of a hidden zero-digit placeholder (`RecordingClockTemplate`), because a timeline placed in the bar itself re-measures it on every tick and `RecordingTalkBalanceCue` reads captions in its own body instead of receiving them from the bar. `RecordingBarLayoutTests` hosts the real bar in a hidden window and fails if a clock tick or a level sample reaches a layout measurement. The main window's root answers AppKit's minimum-size query with the declared 900 × 560 through `WindowMinimumFrame` instead of measuring the whole tree on every caption update; `WindowMinimumFrameTests` fails if that query reaches the content. Low-mic and missing-system-audio flags publish only on transitions. Caption projection owns a separate bounded observation boundary, so audio chunks do not rebuild translation, Apuntador, notes, and window controls. `recording-elapsed-time` and `recording-stop` are geometry-checked by the external-recording XCUITest. SINGLE column (previously two): live captions (`maxHeight:.infinity`) + ScrollView bounded (260) with companion cards + notes + live summary. `micLowBanner` is separate (only when level is low). Translations render as labeled rails under their spoken row (indigo superseded by D643: translation blocks ride the green tint); amber remains reserved for the user's voice.

**Recording/review polish (Jul 14)**: local mic mute in bar (zeros aligned, doesn't control call); floating HUD that grows with current utterance and returns to compact on speaker change/pause; unlimited Apuntador cards newest-first, persisted and reviewable; refine re-derives them; chapter titles with Foundation Models and literal fallback bounded to chapter. `MeetingDetailView` invalidates player/waveform and discards canceled loads when switching meetings so nothing from previous detail leaks into next.

**Live assist area (Sep 2026, D504; consolidated Nov 2026)**: `RecordingView` no longer stacks eight panels inside a pinned 260 pt scroll. `RecordingAssistLayout.split(total:fraction:)` divides the flexible height between the captions and the assist area, both with floors, and a drag handle persists the fraction in `recording.assist.fraction` — a taller window now grows both zones. `RecordingAssistPanel` shows three tabs owned by `RecordingController.selectedAssistTab` (so Library browsing preserves selection): `companion` (default; the unified Apuntador feed combining interview assist and proactive help when enabled above the companion cards), `objectives`, and `notes` (your notes, then the running summary once one exists), with the note field under every tab (D675). Under the tabs, `RecordingFocusSlot` holds the one thing that cannot wait — catch-up first (the user just pressed it), then the newest card addressed to them by name, then the suggested next question — and it survives a tab switch. In the Companion tab, `CompanionCardWindow` keeps the newest three cards open with the answer clamped to four lines plus an explicit "Show all"; older cards fold to their question on one line and reopen on click, and a hand-opened card claims the window so reaching back folds the oldest recency-open card instead of growing the panel. The focused card is excluded from the list so it is never rendered twice. Live cards remain unlimited and persisted for the meeting detail; only the live panel is bounded. Live caption names in the margin use unified `"You"` / `"Others"` labels matching Meeting Detail and Ask.

**Accepted live-input durability**: `RecordingInputPersistence` is one ordered
recording-scoped owner. Note and objective controls submit through
`ApplicationKit.PersistRecordingInput`; visible acceptance and editor clearing
follow the database acknowledgement, never precede it. Failed writes retain
the exact operation and text and stop later acknowledgements. Retry and explicit
discard are controller actions, not view-owned Stop continuations. New automatic
refreshes do not accumulate behind failure. Automatic objective check-off also
uses stable IDs and a revision fence, so an intervening manual edit invalidates
the offered result instead of overwriting it. Repeated or out-of-range detector
indexes cannot duplicate the proposed durable identities.

Stop closes audio first and drains admitted writes before constructing its
snapshot. A failed write keeps the completed capture in the controller and
presents retry/discard without starting another recording or silently leaving
for Library. That pending state remains reachable after Library navigation and keeps launch
recovery deferred until its controller-owned Stop is resolved.
Retry commits the same identity and resumes Stop; explicit discard proceeds
without the unaccepted change. Unsubmitted drafts remain memory-only. Accepted
rows and removals survive process termination because recovery preserves their
canonical storage authority, including when no audio file survived. The bounded
file-handshake adapter used to test Stop races is selectable only in disposable
`AppServices` composition; production recording has no handshake or delay.

**One status strip (Sep 2026, D536)**: the seven stacked recording banners are one `RecordingStatusStrip` under the bar. `RecordingView.notices` ranks every active notice (microphone capture failure, remote capture health, failed live captions, missing system audio, clipping, low mic, captions preparing, translation download or status, direct app tap) into `RecordingNotice` values with a severity, one message and at most two actions; the strip renders the first one and folds the rest behind a "N more" popover (`recording-status-more`, `recording-status-secondary`). Each notice keeps the accessibility identifier it always had (`recording-system-capture-health`, `recording-system-audio-clipping` with `-dismiss`, `recording-transcript-deferred`, `recording-microphone-capture-failure`, `recording-live-translation-status`, `recording-stop-after-remote-outage`), so journeys address the same element wherever it renders. The input-persistence status stays its own row below the strip.

**Apuntador state chip (Sep 2026, D536; consolidated Nov 2026)**: the assist panel's tab row ends with `RecordingApuntadorStateChip` (`recording-apuntador-state`), the sole Apuntador toggle during recording, resolved by the composition from the recording's opt-in, the bundled detector and `AppServices.companionAnswersAvailable` (on-device model or an enabled BYOK provider) into one of four states: Listening for questions (with `recording-apuntador-turn-off`), Questions only (with a Settings link, `recording-apuntador-settings`, and `recording-apuntador-turn-off`), Apuntador is off (with `recording-apuntador-turn-on`), Apuntador is unavailable (with the Settings link). The Apuntador tab's empty state repeats the same explanation, so the feature never disappears. Translated caption lines carry only the `translate` mark (`recording-live-translation-<segment>` keeps the full language name as its accessibility label); the language is named once in the Translate picker.

**Live assist corrections (Sep 2026, D507; amended by D681)**: `RecordingAssistLayout.split` shrinks both floors together when the window is too short for either (since D681, after the captions give way to one clear line) — paying one in full drove the captions to zero height, and with several banners stacked on a small window the meeting had no words on screen. `RecordingFocusSlot.resolve` ranks catch-up and the suggested next question — which have this slot as their only home — above a directed card, which is also reachable in the Companion tab: the previous order let one undismissed directed card swallow every later press of "Suggest a question" for the rest of the meeting, and ranking anything above an item with no other home only moves the loss (D508). The initial note-draft fix moved state above the tab switch; D513 moves both editor drafts to the recording controller because library navigation also reconstructs that parent panel. `LiveSpeakerHints.changed` no longer compares `speakerID`: `SpeakerAttributor` mints a fresh one per pass, so the comparison reported a change every time and the guard suppressed nothing. The divider commits its fraction to `@AppStorage` once on release rather than on every frame, and sets the resize cursor rather than pushing it onto a stack that a teardown would never pop.

**Live editor lifetime (Sep 2026, D513)**: one controller-owned `RecordingDrafts`
value holds unsubmitted note and objective input for the active session. Both
editors bind directly to it, so tab changes and Library browsing cannot discard
typed text. Explicit Add clears only the successfully persisted editor; recording reset
clears both. Drafts are not automatic summary input, and this is not a disk-persistence
or crash-recovery guarantee. Real-app UI coverage types both drafts, reconstructs
the panels, then submits and removes the retained note through individually
identified controls.

**Live assist identity and request ownership (Sep 2026)**: card and action
accessibility identifiers use the card UUID, not its position in the reversed
list. One body evaluation builds the row projection once; the eager stack still
exposes folded rows to accessibility. The panel observes live card identities on
initial appearance as well as subsequent changes, marks all current identities
seen while Companion is selected, and drops retired identities and presentation
overrides. Unread state is set difference, not subtraction of two collection
counts. The controller retires and cancels the other pull-only model before
requesting catch-up or a next question, so the latest explicit request owns the
single focus slot and dismissal cannot resurrect its predecessor. Recording
must still be active. Real-app XCUITest covers dismissal identity, reentry,
folding across tab switches, and both request directions without supplying model
answers or releasing the empty-caption fixture. These tests do not certify
physical VoiceOver focus behavior.

The catch-up card explicitly contains its accessibility children so its container
identifier cannot shadow Dismiss. Objective scrolling follows the last newly
added identity, including several additions coalesced into one observation;
removal-only changes do not move the reader. A real-app fixture releases two
normal objective actions in one caption callback and replaces a Companion card
through normal admission while its tab is inactive. The journey requires the
last objective visible without test-owned scrolling and exactly one unread card
even though the card count is unchanged.

`AppServices` owns the optional `LiveAssistUITestFixture`, admitted from the
selected temporary-store policy rather than independently interpreted launch
flags in controllers or views. It owns synthetic cards, translation, objective
arrivals, the accelerated summary interval, and native Stop-intent simulation.
Production composition never creates it; a summary fixture flag alone cannot
reduce the live interval from 40 seconds to 50 milliseconds. Synthetic card
outcomes cross `recordCompanionOutcome`, retaining the production append/replace
and provenance paths instead of assigning the private card array. This is
composition isolation, not a security sandbox for arbitrary environment paths.


**Ink-on-paper palette (D643)**: `PVDesign` stores each colour as a `PVTone` (light and dark sRGB hex, optional Increase Contrast pair) and exposes `Color`s resolved by a dynamic `NSColor`; `docs/design/ds/tokens/colors.css` mirrors the same values. Surfaces: paper `#FBF7F2`/`#121615` (detail pane in `ContentView`, the Settings form), sunk paper `#F4ECE3`/`#0E1211` (main and Settings sidebars), card `#FFFDFA`/`#191E1C`, raised `#FFFFFF`/`#222826`. Ink `#14201E`/`#EEEBE2`, ink 2 `#46534F`/`#B4BBB6`, ink 3 `#5C6763`/`#8D9692` (ink 2 under Increase Contrast), `onInk` for labels on ink fills. `now` `#B93A22`/`#FF6A4C` is reserved for the present: Record, Stop, the live recording dot and the menu-bar recording peak. `green` `#1F6F5C`/`#7FD1B9` with `greenBg` marks generated content: ✦ and voice-match chips (`ChipLabel`), Insights findings, the Mirror synthesis and live translation blocks. `ok` marks success. `caution` is ink: warnings and errors carry a glyph or weight (`cautionText()`), not a hue. `testColoursComeFromTheDesignTokens` fails on any raw system hue, `Color.accentColor` or `Color(red:)` outside `PVDesign.swift`, and limits `PVDesign.now` to the record, stop and live-dot owners. Secondary text is ink 3, never a system grey: views use the `.ink3` shape style (`PVInk3Style`), which resolves to ink 3, dims to half when its control is disabled and hands back the system secondary on an emphasized selection; Increase Contrast lifts it to ink 2 through the `PVTone` resolver (D661). The same test rejects `.secondary` and `.tertiary` text (`foregroundStyle`, `AnyShapeStyle`, `Color.secondary`, secondary tints). Library sidebar section headers (This week, Earlier, Meetings, Results, Recently deleted) are native `List` sections with an ink-3 semibold `LibrarySectionHeader` (`library-section-<key>`). Where ink 3 sits on an ink tint over sunk paper it falls under 4.5:1, so offer chips (`chipOfferInk`, also the "On your Mac" button through `.pvOfferChip`) and the selected Settings category subtitle use ink 2. The onboarding sheet and the one-time Secreteo notice sit on paper (`presentationBackground`); the idle first-listen bars are ink 3 at 75% (3:1 non-text) and hold still under Reduce Motion. The waveform scrubber resolves its four voice shadings once per draw. `you` `#F2B33D` with `youInk` (`#8A5600`/`#F2B33D`) for amber text, `youBg` for tints and `onYou` for text on amber; cards directed at you ("They asked you") and the live mic meter use it. The Aurora gradients, `brandViolet` and `brandSlate` are gone. portavoz.app (`site/styles.css`) and the DS brand cards wear the same Night values (surfaces `#121615`/`#191E1C`, ink, ink 3, amber and the dark voice hues); the violet brand and its `--brand-*` tokens are retired.

**Motion follows Reduce Motion (D662)**: every animation goes through `PVMotion` (`PVMotion.swift`): `.pvAnimation(_:value:)` and `PVAnimationTimeline` read `accessibilityReduceMotion` themselves, and `PVMotion.perform` and `ScrollViewProxy.pvScrollTo` take the flag as a required argument, so the state change still lands and only the easing goes (a nil animation jumps the same way). Under Reduce Motion the recording dot (`RecordingLiveDot`, shared by the bar and the HUD) stays solid, the mic meter and the first-listen bars follow each level sample without easing (idle bars stop rippling; live bars never use the per-frame timeline), the meeting transcript, the live caption viewport and Ask jump instead of gliding, and live captions keep their distance fade without shrinking or blurring (`TranscriptFocusVisualPolicy`). `testMotionGoesThroughTheReduceMotionHelper` fails on `withAnimation`, `withTransaction`, `.animation(`, `TimelineView(.animation)`, `.transaction`, `.symbolEffect`, `.phaseAnimator` or `.keyframeAnimator` outside `PVMotion.swift`, on a literal `reduceMotion: true/false`, and on a file that passes `reduceMotion:` without reading it from the environment.

**Surface appearance follows user preference and system accessibility**: `SurfaceAppearance` (`Sources/PortavozDesignKit/SurfaceAppearance.swift`, `@AppStorage("surfaceAppearance")`) toggles between `Glass / System` (`.system`, preserving macOS Liquid Glass chrome and system materials on floating panels, menus, sheets, and popovers) and `Solid / Flat` (`.solid`, forcing opaque `PVDesign` paper/card surfaces, visible window toolbar chrome with `@available(macOS 26, *)` scroll-edge hiding, opaque sheet/popover/menu-bar surfaces, bordered floating panels, and flattened button/card elevation). `ResolvedSurfaceAppearance.resolve(...)` always forces opaque surfaces when `accessibilityReduceTransparency` or `colorSchemeContrast == .increased` is enabled, with `increasesBorderContrast` strengthening `PVDesign.line` hairlines to `PVDesign.line2`. While macOS forces opaque surfaces, Settings shows the picker locked on Solid / Flat (`displayedPreference`). Surface modifiers switch values or backgrounds, never the wrapped `content`, so a flip keeps each window's view identity and state.

**Display type (D644)**: `PVFont` (`Sources/PortavozDesignKit/PVFont.swift`) registers the bundled Fraunces faces (`Resources/Fonts/Fraunces/`, copied to `Contents/Resources/Fraunces` by `make-app.sh`) from `PortavozLauncher` before the app starts; the CLI path skips it. `.pvDisplay(_:)` applies a `PVDisplayStyle` role with its wght/SOFT/opsz variations (WONK 0), -0.012 em tracking and `@ScaledMetric` sizing: `.title` (40/480) on Today, Commitment Radar, Insights, the onboarding steps and the meeting-detail title; `.section` (21/520) on the Today card heads, Radar group heads and Insights section heads; `.countdown` (172/340, SOFT 100) and its lighter `.countdownTrail` (172/300) draw Today's countdown hero (120 pt `.countdownCompact`/`.countdownTrailCompact` below the wide arrangement), and `.heard` (19 italic) is ready for quoted speech. `DisplayTimeText` draws the recording clock in `.clock(size: 24)` with equal digit cells, since Fraunces has no tabular figures. Without the font every role falls back to New York at the nearest system weight. Positions on a recording's time axis (m:ss) use the time-code role, SF Mono through `PVFont.timeCode(_:weight:)`: transcript lines and chapters, brief and to-do provenance on Today, "stopped at", summary sources, notes, Apuntador, companion cards and live-assist sources, the split editor's "Split at", search hits and Ask citations; `PVFont.timeCoded` sets only the time run of a line that also names a meeting. Clock-of-day labels ("5:00 AM") stay SF with monospaced digits, and the ticking recording and player clocks stay Fraunces. `--bundled-assets-status` prints `displayFontRegistered`, and `scripts/verify-app-payload.sh` rejects an app that reports `false`. Settings › Data ends with a Typeface section crediting Fraunces under SIL OFL 1.1 with a link to `THIRD_PARTY_NOTICES.md`.

**Accent**: `PVDesign.accent` is the ink. The root `.tint` is `PVDesign.controlTint`: ink in light and ink 3 in dark, because native switches, checkboxes and sliders draw a white knob or tick on it and the dark ink left the knob near 1.5:1. Views Portavoz draws itself use `PVDesign.accent`, never `.tint`, for active or emphasized text; the colour test enforces it. `AccentColor.colorset` (`#14201E`/`#EEEBE2`, compiled by `make-app.sh`) follows the ink, so primary buttons, selection and focus are neutral. `Color.accentColor` stays out of the app target. What macOS paints natively (list selection, focus rings) still follows the user's system accent. `VoicePalette` holds five voice hues (Cobalt, Madder, Moss, Clay, Lagoon) plus `unnamed` grey; `VoiceHue.paletteSize` is 5 so you plus five others keep a colour. Voice hues fill pills, bars and strips; voice names stay ink on the tint.

**Family controls (D646)**: `PVComponents.swift` holds the shapes shared with Secreteo. `PVButtonStyle` draws `.pvPrimary` (ink fill, `onInk` label), `.pvSecondary` (raised fill, 0.5 pt `line2` hairline) and `.pvStop` (`now` fill, `onNow` label) on an 8 pt radius, 24/30/32/36 pt tall for small/regular/large/extra-large control sizes, dimmed to 45% when disabled; focus keeps the system ring. Every former `.borderedProminent` button and every default-action (Return) button uses `.pvPrimary`, which an architecture test enforces; Record buttons use `RecordLabel` (red dot + title) (the sidebar New recording and Today's Record controls), and the recording toolbar's Stop is `.pvStop`. Secondary buttons, Settings' included, use `.pvSecondary`, never the native `.bordered`, including the onboarding's step actions (Listen, Use my first listen, Enroll my voice, Back, Allow, Connect, Download now, Try again), so its footer's Continue is the only primary; inline links such as Radar's source meetings use `.pvLink` (ink, never the system blue) (D685). Chips use `pvPill` (22 pt capsule, 11 pt semibold); `pvNeutralChip()` sets ink 2 on the offer tint for chips that state a fact (an automation's capabilities, "Suggested" on a commitment candidate) and backs `.pvOfferChip`; Radar's activity badges are pills tinted by their `PVStatus` tone. The suggestion chips in `ChipLabel.swift` (dismissible and undoable) keep the ✦/voice suggestions on the green tint. `StatusPill` is the solid "Now h:mm" label of Today's day axis; the meeting player's clock is ink (D659). `pvCard(.outlined)` (full width, card fill, 1 pt `line`, 10 pt radius, secondary text in ink 3) frames commitment inbox candidates, whose `PVCardCaption` reads "Commitment · suggested due <date>"; Cards that sit on paper (Insights tiles, Radar filters, Ask memory, Apuntador and catch-up panels, transcript correction blocks, Settings ledger tiles, onboarding rows) use `pvCardSurface(cornerRadius:)` (card fill and 1 pt `line`, the same surface as `pvCard(.outlined)` without its layout); text editors and previews inside sheets sit in a `pvWell` on `paperSunk`; sidebar search fields, meters and rings use `line`. No view uses a system `.quaternary` fill (D685). `pvCard(.generated)` puts Insights findings and live translations on `greenBg` and sets the hierarchical secondary and tertiary styles to ink 2 and ink 3 so they stay above 4.5:1. `PVSegmentedControl` (one button per segment, `isSelected` on the chosen one) replaces the in-content pickers of Insights, Commitment Radar, Ask and the transcript language; it and the other rows of button tabs (margin tabs, recording assist tabs, Ask sources, summary gutter) are one keyboard focus stop whose arrow keys move the selection (`pvArrowKeySelection` in `PVSegmentedControl.swift`, D684); `.pvCheckbox` draws the to-do checkboxes on Today, Library and the summary. Settings forms keep native switches, pickers and pop-up menus.

**Many voices (D647)**: `VoiceCast` (ApplicationKit) assigns every voice a `Tint` (`.you`, `.hue(i)` or `.grey`) and `VoicePalette.color(_:colorScheme:)` maps it. `MeetingReviewCore.voiceCast` is built once per load from speakers and the durations of the readable rows the transcript shows (`readableRows`, D688), ordered by talk share; you plus the five voices with most talk form `voices`, everyone else is `others` (grey, by talk share). Only named voices in `voices` hold a hue: their `VoiceHue.index(name:)`, or the next free hue when an earlier-heard name already holds it (the detail and the sidebar mix both order members by each voice's first segment, so a clash resolves the same way on both). The meeting header's Voices table (D655) draws `voices` as rows, then an "Others · n" row (`cast-others`, value Expanded/Collapsed) that opens the folded rows; transcript rows and Meeting health dots read the same cast. Sidebar rows draw the stored voice strip with the cast from `VoiceCast(columns:)` and Today recasts it on its page cast (D663), so folded voices are grey where they spoke. Insights' "Who you talk with" rows give each person's share of the bar and avatar their cast colour (the sixth person is grey). Live caption pills carry S-labels only, so remote voices are grey; `VoiceCast` also supports a `.recency` cast (current speaker first, then most recent) whose `previous:` keeps a name's hue across re-ranking and relabelling, but no live surface draws it yet. A `page:` cast colours one page across several casts: a voice it knows by key keeps that tint, grey included, and a new named voice takes a hue it left free.

**Voice strip (D649)**: `VoiceStrip` (app) draws a `VoiceStripColumns` (ApplicationKit: stored columns, the tint of each voice index and the cast) as the meeting's flat time axis. A `Canvas` folds the stored 200 columns to one per 2 pt (`VoiceColumns.resampled`, which runs `VoiceColumns.bin` over the stored runs), calms lone columns at row size, and fills one rect per run (`VoiceColumns.runs`) over a `PVDesign.line` track; silence stays track and an index without a tint draws as track. Sizes follow the board: `.row` 6 pt high with radius 3 (sidebar, Today), `.player` 18 pt (D671) and `.live` 12 pt with radius 5. Hooks for later screens: `only:` draws one voice for a Voices-table row, `progress:` dims the unplayed part to 0.45 (0.7 in dark, which keeps every tint at 3:1 against the dark track) and, above row size, adds a 2.2 pt ink playhead overhanging 4 pt, and `ticks:` draws chapter ticks in ink at 0.45 opacity. It is one accessibility element, "Who spoke when", valued with the cast ("You 25%, Marta 30%, Others · 2", locale-formatted shares); nothing animates. `LibraryModel.State.voiceStrips` feeds the strip under every sidebar row, where the row's `library-meeting-<id>` identifier reaches it, and in Pick up where you left off, where it is hidden from VoiceOver because the row button would read its label before the title; a meeting with nothing attributed shows only the track and is hidden from VoiceOver. The talk-share mirror's recent average reads the same stored strips (`voiceColumns(for:)`), so it honours speaker corrections; the raw-segment `voiceMixes(for:)` query is gone.

**Voices table (D655)**: `MeetingReviewCore.voiceTable` (`MeetingVoiceTable`, ApplicationKit) is built once per load from the cast and the readable rows (D688): one row per cast voice that spoke (`rows` in cast order, `others` by talk share), each with its turns (runs of its rows until another voice's row starts), on one time axis: the meeting's length, stretched to the last turn. Once
audio is prepared and covers every turn to within a second, each row draws on the player's `PlaybackTimeline` instead
(`MeetingVoiceTable.Axis`, read from the session's fixed `timeline`, never its
observed clock), so turns sit where the player's strip draws them, long
silences short (D686). `MeetingVoicesTable` (app) replaces the header's speaker pills: a "Voices" caption with "n voices" (or "n voices · m in colour" once some fold), then 28 pt rows under a hairline with the voice dot (an open grey ring while unnamed), name (`cast-speaker-<label>`), share, talk time, the row's `VoiceTurnsStrip` (`voice-turns-<label>`; every turn drawn exactly, at least a point wide; VoiceOver reads "Turns" and their count), which fills the row up to a trailing column as wide as the widest row's suggestion chip and Only button so every strip ends on one edge (D660), and an Only button (`voice-only-<label>`, selected while `voiceFocus` is that voice; `MeetingPlaybackSession.toggleFocus(on:turns:)` starts playback when paused, and a second click plays everyone). Clicking a name opens the name sheet (below); the context menu still offers Rename… (`cast-speaker-rename-<label>`), and the name's VoiceOver action plays that voice's next turn. Clicking the strip plays the turn drawn closest to the click (`MeetingVoiceTable.Row.turn(nearest:on:)`); its VoiceOver action plays the voice's next turn after the playhead (wrapping to the first; a seek landing within 0.1 s short of a turn counts as on it), and without audio either reveals the line instead. The transcript's margin names open the same sheet.

**Name sheet (D699)**: `SpeakerRenameSheet` (`speaker-rename-sheet`, a `MeetingDetailFlowState` sheet route that replaced the rename alert) is titled "Name S1" and has a Listen button (`speaker-rename-listen`, shown with audio) that plays the voice's next turn behind the sheet. The field (`speaker-name-field`, an `AutoSelectTextField` that opens with the current name selected) filters up to six known names below it (`speaker-name-candidate-<n>`) from `ListSpeakerNameCandidates` (spec 03): those starting with the text, then those with a word starting with it, then those containing it. Each row shows its source as an icon with a tooltip: invitee, named here before re-transcribing, remembered voice, remembered person, recent meeting. A name another voice of the meeting carries is shown disabled. ↑/↓ move a highlight that Return picks; Return with no highlight, or Save (`speaker-rename-save`), saves the text as typed. A typo one edit away from a known name (two from a name of eight or more characters) adds "Did you mean <name>?" (`speaker-name-did-you-mean`), which saves the known spelling. Clicking a row saves it. Today's rename popover lists its calendar and remembered-voice candidates through the same `SpeakerNameCandidates.merge`. `-seed-known-speaker-names` adds an earlier meeting whose voice is named "Alejandro Gonzalez". A remembered-voice match shows in its row as "Sounds like <name> — name" (`detail-voice-suggestion-<label>`, dismiss `detail-voice-suggestion-dismiss-<label>`). A voice that matches another voice of the same meeting shows "Same voice as <name> · <match>% — merge" instead (`detail-voice-merge-<label>`, dismiss `detail-voice-merge-dismiss-<label>`, D691); the row context menu offers "Merge into" every other remote voice (`cast-speaker-merge-<label>-<target>`) and, on a voice that absorbed another, "Separate <name>" (`cast-speaker-separate-<label>`). A folded voice leaves the table because its lines are corrected to the other voice. The "Others · n" row lists the first three folded names and "+k"; while it is collapsed, a folded voice still shows its row when it offers a name or a merge, or is playing alone. Under 620 pt the talk-time column hides and Only shrinks to its glyph. The player's "Play:" menu is gone. Solo-voice meetings collapse to a single summary line, and multi-speaker meetings surface questions and interruptions inline inside `MeetingVoicesTable` (`detail-meeting-health` totals in the header; rows carry no badges, so every strip still runs up to its row controls per D660), saying "No questions or interruptions." when there are none.

**Meeting title bar (D668)**: the toolbar's navigation item draws `MeetingDetailBreadcrumbBar`: back and forward (`detail-back`, `detail-forward`, dimmed when the history has nowhere to go; ⌘[ and ⌘] live in the View menu, D684), then the crumb (`detail-breadcrumb`) with the section the meeting was opened from (`detail-breadcrumb-origin`, a button that opens it) and the meeting's title (`detail-breadcrumb-title`), sized by `MeetingDetailBreadcrumbLayout` so it truncates before reaching the actions. `DetailNavigationHistory`, held by the observable `DetailNavigation` that `ContentView` owns, records every detail-route change except its own steps, keeps 50 and skips deleted meetings; `meetingTitleBar` owns the measured frame so a resize re-renders only the title bar. The window title is the meeting's display title, hidden from the toolbar with `toolbar(removing: .title)`; the row is the page's paper under the default soft scroll edge. The page title, the crumb and the window title use `MeetingRowTitle.page`, which drops a leading ISO date and the default template's time after it; sidebar rows and Today keep `MeetingRowTitle.display` (date only), so same-day default titles stay distinct. The first crumb reopens the exact route it came from, a focused Radar included, and back or forward never land on a recording route unless a session is live, since an idle one would start capture.

**Calendar link (D741)**: beside the kicker, `detail-calendar-link` reads "Link event", the linked event's title, or "Linked event" when the title cannot be read. It is hidden while calendar access is denied, unless the meeting is linked. It opens a popover with the timed, not declined events within 12 hours of the start, one per meeting even when it is synced to several calendars, nearest first (`detail-calendar-event-<n>`, a check on the linked one), and `detail-calendar-unlink`. Only that click may ask for calendar access. A change drops the calendar name chips and asks the 1:1 rule again; it renames nobody. A refused name, from any source, stays away while its speaker can get another. A meeting that needs attention is asked like a ready one; one still processing is asked when it ends. A merge into the open meeting reads the link and its names again. Names read before a change are read again, and a failed link read keeps the link shown. The link loads beside the title, structure and chapter suggestions, never after them, and picking the linked event again changes nothing. `-seed-calendar-link` with a disposable store serves two synthetic events.

**Meeting document header (D656)**: the page opens like a document. A kicker line (`detail-kicker`, `PVCardCaption` in ink 3) reads day · time · duration · the spoken language in its own name (shown uppercased, "ESPAÑOL"; the accessible value keeps "Español"), from `MeetingDetailPresentation.meetingKicker`, with the privacy receipt at its end; the segment count is gone. The Fraunces title carries the ✦ title suggestion and no pencil. Every meeting action sits in the window toolbar (`MeetingDetailActionSection`, one `ToolbarItem` without a shared glass background); the toolbar builds its values inside `MeetingDetailScopedContent`, so the trim offer's read of the playback duration invalidates only the toolbar, and the trim confirmation is a `MeetingDetailFlowState` dialog route like the Gist one. The summary is a standfirst: a 118 pt right-aligned gutter holds "✦ Summary" (`summary-tab-0`, green while selected) and one count per section ("Decisiones · 2", "To-dos · 0/1"; `summary-tab-<n>`, `summary-tab-todos`, `isSelected` on the chosen one), then the version badge and the Structure (`detail-structure-menu`), copy, claim review and regenerate (`detail-regenerate-menu`) menus; switching to the To-dos tab (`summary-tab-todos`) unifies pending commitment confirmation inline with action items (Review and confirm… `action-item-<id>-confirm`, Review later `action-item-<id>-defer`, Dismiss `action-item-<id>-dismiss`) and hides the separate inbox block below; the column beside it shows the overview in Fraunces 19.5 pt (`PVDisplayStyle.standfirst`, `detail-standfirst`) or the chosen section, and a hairline closes the block so the transcript starts right below. The recipe and thin-summary suggestions sit in the flow under the lede (D660) in a `FlowLayout` that wraps them, so a chip truncates only when it alone is wider than the column; the page scrolls (D658), so a chip that loads late only grows the block.

## Palette ⌘K «Pregúntale a tu semana» (Jul 2026 — design system 6a-1)

`CommandPaletteController` is process-scoped in `AppServices` and works with
the main window closed. Its borderless 620 pt `NSPanel` remains a real key
window for text input, closes on key loss, and has a stable window identifier
for app-only visual evidence. Only an explicitly accepted disposable-window
isolation run raises the palette and other floating utility panels to the
same level as the isolated main window; normal launch levels are unchanged.
⌘K is registered through `CommandGroup`, so it
also works without a main window. `CommandPaletteModel` owns query, instant
results, answer state, search/answer tasks, and a generation fence; every close
or new query cancels old work, so a result from a prior panel cannot publish
into a later invocation. `AskModel` separately owns the full Ask route's draft,
conversation, progress, and answer task for one main window.

Both surfaces use `ApplicationKit.AskMeetings`. Typing requests up to six FTS
results with snippet, title, and timestamp; Enter requests hybrid local evidence
and an optional on-device answer. `SearchQueryTextField` preserves Tab focus traversal while exposing Up/Down recall (`palette-history-<i>`, `palette-history-remove-<i>`) and filtered `.commandPalette`-scoped query history backed by device-local SQLite, recording on Enter or result navigation when enabled in Settings › Data & privacy; while disabled, saved queries are neither suggested nor recalled. Missing generation degrades to complete
evidence rather than losing citations. Citation controls pass storage-
independent identity and time to composition, then set the one-shot,
meeting-scoped detail seek; the palette reopens a main window only when none is
visible. ⇧⌘C copies the
answer and citations through `ApplicationKit.AskMarkdown`. The views and panel
import no StorageKit, IntegrationsKit, or IntelligenceKit. Disposable bilingual
UI coverage verifies the full Ask answer, instant palette results, generated
answer, app-panel-only screenshot, and exact three-second citation seek (D100).

## Window navigation commands

`LibraryCommands` puts Back (⌘[) and Forward (⌘]), then Today, Ask, Insights
and Radar on ⌘1–⌘4 in the View menu, next to `SidebarCommands` (⌃⌘S), and ⌘F in
the Edit menu. The main window publishes `LibraryCommandActions` through
`focusedSceneValue`, so the commands act on the key window and still work while
the sidebar is collapsed: ⌘F restores the sidebar column and then focuses
library search. Back and Forward step the window's `DetailNavigation` from any
destination and are disabled when it has nowhere to go (D684); the meeting's
chevrons call the same history without owning the shortcuts.

## Insights (Jul 2026) — library dashboard

`Route.insights` (button in sidebar): tiles (meetings, hours, average duration, weekly streak, most active day), a 12-week × 7-day rhythm heatmap with zero weeks retained (each day is a button whose label and popover give its date and count; the grid also carries a VoiceOver summary), frequent people, pending gauge, and local findings. ApplicationKit owns `InsightsScope`, `LibraryStats`, `InsightsFindings`, and the complete storage-independent `InsightsReadModel`; calculations inject calendar/now. A per-window `InsightsModel` combines four app-mapped Store observations: live meeting chronology, participant/commitment facts, voice balance, and finding evidence for at most the 60 newest live meetings in the selected scope. Meetings without `endedAt` count but do not drag the average; no-decision findings require summarized evidence, and recurring topics fold case and accents (preserving display text), filter EN/ES weekdays, months, and language names, exclude participant names and their parts (ignoring bracketed text and bilingual function words; a part never hides an all-capitals term), and open the newest matching meeting. Everything remains 100% local. Writes refresh only the query families whose explicit base-table regions changed; scope changes restart the bounded finding observation without a process-wide reload.

## Resident menu bar (Jul 2026)

`MenuBarExtra(isInserted:)` bound to `@AppStorage("menuBarEnabled")` (toggle in Settings → Menu bar, on by default; never inserted for an isolated benchmark): the Portavoz mark drawn by `MenuBarIcon` from `PortavozMark` (D645): a template at rest, and while recording the strands in the menu bar's label colour with the middle swell in the live red, followed by the elapsed time drawn into the same image (`MenuBarIcon.recording(elapsed:)`), ticked by `AppServices.menuBarClock` (`MenuBarElapsedClock`) once a second while the phase is recording — "am I recording, and for how long?" at a glance. **Architectural precondition**: `RecordingController` lives in `AppServices.recording` (shared), so the recording view, the HUD and the menu bar observe the same session and navigation never orphans a recording.

The panel (`MenuBarContent`, 330 pt, D676) while a meeting records opens on the live meeting: the red "Recording" kicker and the elapsed time in the display clock face, the meeting's title, a voice strip of the whole call so far ending on a red now edge (`RecordingNowStrip`) and the speaker line "You speaking · then S1, S2 … 12 voices" (`LiveSpeakerLine`: the first row of the live Voices table, then the next two; with nobody speaking, "Last heard: S1, You, S2"). Those parts read `RecordingLiveVoicesModel` in their own child views, so they redraw at most once a second and never per microphone sample. Then Stop (`.pvStop`) and Ask (`.pvSecondary`); at rest Record (`.pvPrimary` with `RecordLabel`, fronting the primary window with `pendingRoute = .recording(nil)`) and Ask. **Next · in 15 min** names the next calendar event (never prompting for access) with its start time and up to three invitees, Prepare brief (green, the exact-preview flow of D322) or Brief prepared, dismiss, and Record for that event unless a recording is running. **Recent** lists the three newest finished meetings with a 36 pt voice strip each (one shared cast, so a person keeps one colour down the list), the green automations badge with the open-commitment count, and the clock time for today or the date before. The meeting being recorded is not listed: the panel already leads with it. App rows close the panel: Open Portavoz, Launch at login (native checkbox, `SMAppService.mainApp` — requires /Applications, the installation story) and Quit, without shortcut labels. Identifiers: `menu-bar-panel`, `menu-bar-kicker`, `menu-bar-elapsed-time`, `menu-bar-recording-title`, `menu-bar-live-strip`, `menu-bar-speaker`, `menu-bar-stop`, `menu-bar-record`, `menu-bar-ask`, `menu-bar-next-meeting`, `menu-bar-record-next`, `menu-bar-recent-<meeting id>` (its value reads the strip's cast), `menu-bar-open`, `menu-bar-launch-at-login`, `menu-bar-quit`. `MenuBarUITests` drives the panel in the disposable main window (`-show-menu-bar-content`); with `-simulate-live-voices` it also starts the scripted twelve-voice call without mounting the stage.

The floating HUD (`RecordingHUDView`, 400 pt) puts the clock, who is speaking (glyph and bold name in a fixed 52 pt slot, so a new speaker never moves the row) beside a 96 pt strip of the call with the red now edge, then Note, Return to the full window and Stop as 28 pt round buttons. Under a hairline sit the latest caption and the mic meter, the capture warnings, and the "Note at 12:04…" field when Note is on; a saved note closes it. The clock and speaker row is the drag handle (`recording-hud-drag-handle`): the panel's `NSHostingView` takes every mouse-down, so `isMovableByWindowBackground` never moved it (it is now off: the handle is the only way to move the panel), and `FloatingPanelDragHandle` moves the window itself from mouse-down to mouse-up (first mouse accepted, so it drags before the panel is key) and posts `floatingPanelDragEnded` on release; the buttons beside it keep their clicks. `RecordingHUDController` remembers only those drops, as a `RecordingHUDAnchor` in `recordingHUDAnchor`: the left edge plus the edge the panel grows from (the bottom when dropped in the lower half of the screen, the top otherwise) and that edge's position. Growth, reopening and display changes all lay the panel out from the anchor, clamped into the visible frame of the screen it overlaps most, or the main screen when that display is gone; a clamped frame is never remembered, so the panel returns to an external display when it is reconnected. A `-use-temp-store` launch keeps the anchor for the process only. The call nudge and meeting reminder banners use the same handle on their text (`active-call-drag-handle`, `meeting-reminder-drag-handle`) but stay transient and always open top-right. `recording-hud-panel`, `recording-hud-speaker`, `recording-hud-strip`, `recording-hud-drag-handle`, `recording-hud-note`, `recording-hud-expand` and `recording-hud-stop` are covered by `RecordingStageUITests`, which also drags the panel with real mouse events (`click(forDuration:thenDragTo:)`; the touch-only `press(forDuration:thenDragTo:)` sends no mouse events on macOS) and checks it reopens where it was left.

## Host support snapshot (D520)

The existing Your-data support-export action adds format-3 `environment.host`:
physical RAM, optional current process footprint and cumulative CPU seconds,
optional known thermal state, Low Power Mode, and a canonical
closed-family residency snapshot. Each family carries lifecycle state, active
lease count and an optional owner-measured footprint. Export neither acquires nor
releases runtime leases. Missing process measurements are omitted rather than
reported as zero. Governor memory pressure is not included: its initial nominal
policy value is not a sampled host measurement. A future native thermal case is
omitted, not converted to the governor's conservative fallback. Old reports
without a host object still decode.

Sampling happens only at the explicit export call site, after readiness reads;
there is no persistent host history, polling or network transmission. CPU seconds
are not gesture latency. Existing capture/job timings remain independently
identified. The disclosure and exported JSON are covered by the actual Settings
XCUITest in both locales; physical-machine qualification remains separate.
Exports also retain compatibility with field collection and reliability checks:
both accept format 3 while preserving format-2 readers' existing workflows.
The collector rejects unknown host fields and invalid typed measurements before
creating an evidence package; it does not certify an unobserved real-world check.

## Meeting transcript translation

**Meeting transcript translation (D595).** The transcript header's
`detail-transcript-translate` menu (`-en`, `-es`; disabled below macOS 26,
where the headless `TranslationSession` does not exist) calls
`RequestTranscriptTranslation` with the reading's transcript and correction
revision and kicks post-capture processing. `ProcessPostCaptureJobs` claims
`transcript-translation` only when composed with a `TranscriptTranslationWorker`,
which recomputes the fingerprint for each language against the current reading
(no match cancels it as superseded), translates each row whose recognized or
detected language is the other one through `TranslateText`, and publishes.
The worker validates its persisted lease before each translator call; rows kept as
spoken need no read. Cancellation, lease reclamation or a purged meeting stops it at
the next call and lets the serial drain claim the next job. The current call must
return first, and publication's atomic ownership fence rejects its result.
Missing languages or an unsupported pair cancel the job with
`translation.languages-missing` or `translation.unsupported`; a timed-out or failed
line fails it for one retry. Meeting Detail observes translations as their own
section; `MeetingTranscriptTranslationState` derives the activity from the latest
translation job (mapping `ProcessingJob.errorCode` to a typed `FailureReason`: `.missingLanguages`, `.unsupported`, or `.temporary`) and swaps translated rows into the shown reading. The header
shows `detail-transcript-language` (Original or a stored language),
`detail-transcript-translation-stale` for an older reading,
`detail-transcript-translation-cancel` while it runs,
`detail-transcript-translation-settings` (Settings › Audio & transcription) for missing languages,
`detail-transcript-translation-unsupported` (the pair is unsupported: Translate stays, without the language that just failed for this reading),
and `detail-transcript-translation-failure` for retryable failures.

**Meeting Detail clarity controls.** `MeetingDetailView` pins a compact jump bar as the page scroll's top safe-area inset, so it stays in place while the page scrolls and the page keeps the player's column when scroll bars always show (`detail-section-jump-bar`, `detail-jump-summary`, `detail-jump-transcript`, `detail-jump-notes`) jumping to `detail-anchor-summary`, `detail-anchor-transcript`, and `detail-anchor-notes` (focusing the side Notes panel in wide layout). `MeetingExecutiveBriefView` wires real interactive `.pvCheckbox` toggles (`summary-brief-todo-toggle-<uuid>`) with `.accessibilityElement(children: .contain)` and renders explicit `"+N more"` / `"+N more sections"` buttons (`summary-brief-section-N-more`, `summary-brief-todos-more`, `summary-brief-more-sections`) whenever content is truncated. `MeetingVoicesTable` renders labeled counts (`"N questions"` / `"N interruptions"`) instead of bare icons, and `MeetingGeneratedDocumentSection` labels nil-speaker source chips as localized `"Other · 0:00"` (surfaces that look up no speaker show the time alone). A requested translation is
shown once it is current; a translated reading cannot be corrected. Translation
jobs are left out of the trust section and labelled in the background work
center. Disposable launches use `MeetingTranslationFixture`, which tags each line
with its target; `-seed-meeting-translation-missing` reports missing languages and
`-seed-meeting-translation-unsupported` refuses English only. `-seed-long-summary` overflows the
Executive Brief so each "+N more" button is on screen.

**Translated export (D608).** `MeetingStore.meetingLibrarySnapshot` reads
translations with the transcript, and `MeetingLibraryDetail.translations` carries
them to `MeetingDocumentProjection`. `MeetingDocumentOptions.translationLanguage`
selects one; the projection requires it to match the transcript revision and the
correction revision it exports, else `ExportMeetingDocumentError.translationUnavailable`,
and swaps translated rows in with the target language. `MeetingDocumentContent`
names the language: Markdown titles the transcript as a translation made on this
Mac, VTT adds a `NOTE`, and the prepared file name gains ` (<code>)`. The export
menu shows `detail-export-translation` (`-original`, `-<code>`) only while a
current translation exists; the choice lives in `MeetingDetailFlowState` and
returns to Original when that translation goes out of date. Meeting bundles
ignore it.

## Optional Apple live speech (D554)

`meetingLiveSpeechEngine` is the
meeting app preference. Meetings default to Parakeet; an unknown stored value,
including 1.x's dictation-only `parakeetUltra`, resolves to Parakeet. The Settings
picker enables Apple Speech only on macOS 26+ (below it a stored Apple Speech
choice resolves to Parakeet), explains that it needs a fixed
English or Spanish language, and inspects installed OS assets without
requesting an asset download. The separate Prepare button may download through
Apple's asset owner only after an explicit click and refuses admission if
meeting capture is already active. Only one language prepares at a time; choosing
another language shows progress instead of offering a button whose action would
be ignored. A temporary-store-only client supplies deterministic EN/ES preparation
receipts for XCUITest; it does not serve the actual recognizer. Live acquisition
re-checks readiness, so a missing or removed asset is never silently treated
as a working session. Meeting capture remains audio-first and starts a
bounded hot attachment; early or failed live coverage forces durable recovery.
It does not change batch transcription or the default multilingual path.
The versioned portable-settings allowlist does not export the live-engine
selection: importing settings on another Mac must not silently select an OS
asset that may be absent or trigger an unreviewed preparation action.

Apple `SpeechTranscriber` emits replaceable ranges rather than Parakeet deltas.
Only finalized monotonic ranges enter `CaptionCoalescer`, assistance,
translation, summary, or saved meeting facts. The latest volatile range per
channel is a stable-ID display preview; it is cleared on its confirmation,
failure, reset, and Stop, but an earlier final does not erase a later pending
preview. An unconfirmed tail at stream end fails closed (recording
retains audio for durable recovery). The recording attacher
enforces the captured hardware channel on every result, because the OS adapter
currently labels both microphone and remote system results as microphone.
The transient range marker is excluded from `TranscriptSegment` coding.


## Today (home) — the default destination (D495, Sep 2026)

`Route.library` and the empty route render `HomeView`, the screen a daily
caller lands on. Its header is the window's title-bar row (`HomeToolbar`,
D665): `Today` (`home-title`) with the date on the leading edge, then on the
trailing edge the Ask field (`HomeAskField`: `home-ask-field`, submit
`home-ask`; its leading glyph `home-ask-suggestions` is a plain ink-3 menu of
three ready questions, `home-ask-chip-<n>`, that submit through `AskModel`
before routing to Ask) and, when skill offers await review, the green
`Automations · n to review` pill (`home-automations`) that opens Settings on
Automations. The window keeps the title "Today" for the Window menu, but the
toolbar draws the day instead of it. `HomeToolbarLayout` measures the day and
the pill and gives Ask 240–330 pt; when even 240 pt does not fit, Ask folds
into its glyph (`home-ask-open`), which opens the same field in a popover, so
nothing in the row truncates. The page below scrolls as `home-scroll`. `LibraryModel.State.pendingAutomations`
holds the count (`LibraryModelClient.pendingLibraryAutomations()`, backed by
`loadSkillOfferReview()`), re-read on the agenda timer, when Today
appears and when its window becomes key again; the library observation never waits on it. It counts the same
validated page Settings lists.

**Next meeting hero** (`HomeNextMeetingHero`, `home-upcoming-<id>`): the first
event of today, else the first of tomorrow. For today a `TimelineView` on
`CountdownSchedule` (a tick per minute while more than an hour remains, per
second in the last hour, and none after the start) redraws only the kicker and
the numeral: `NEXT MEETING · STARTS
<time> · IN` (ink; red is kept for a meeting under way) above a 172 pt Fraunces countdown (`.countdown`, lead unit in ink,
`.countdownTrail` smaller unit in ink 3, `MIN` or `H` beside it; 120 pt
`.countdownCompact`/`.countdownTrailCompact` below the wide arrangement) whose digits
sit in equal cells (`DisplayTimeText`), so it keeps its width and nothing
around it moves; `NextMeetingCountdown` gives mm:ss up to an hour and whole
h:mm beyond it, and switches to a red `Now` (`NOW · STARTED <time>`) at the start
time; at the event's end the hero re-reads the agenda, which drops it. The numeral is one
accessibility element (`home-upcoming-countdown`) read as the relative start.
Tomorrow's hero shows `NEXT MEETING · TOMORROW · <time>` without a numeral.
Below: the title (`.title`), invitees as voice dots coloured by
the page cast's `hero` (calendar order, you last, past five folded into "Others · n";
`home-upcoming-invitees`), then platform · duration · recurrence from
`UpcomingEvent.platform`/`durationMinutes`/`recurrence` (a recurrence only for a
plain every-period rule; only what the calendar
gave; decoding drops an end before the start and an unknown platform or
recurrence), and the actions `Record` (`.pvPrimary`, ⌘R, event-linked, `Return to
recording` while a capture is live,
`home-upcoming-record-<id>`) and `Open brief` (`home-upcoming-brief-<id>`).
With nothing scheduled the hero shows the calendar offer
(`home-calendar-offer`) or "Nothing scheduled", and `Record now` / `Return to
recording` (`home-record`, ⌘R).

**Brief card** (`HomeBriefCard`, `home-brief`) beside the countdown: what each
person said in the hero event's previous occurrence. `LibraryModel.State.briefPreview`
holds one `BriefPreview` per occurrence (event identifier plus start) from
`LoadMeetingBriefLines` (D651); `HomeView` sends `.loadBriefPreview` when the
hero, the source meeting's voice strip or `libraryRevision` changes (bumped
only when a meeting row's identity, title, times or transcript revision, or the
open to-dos, change, so a live recording's caption writes do not reload it), and
the model reloads it after preparing the hero's brief. After the first load the
model also follows the occurrence's stored source (`observeMeetingBriefSource`,
D682) and reloads when its lines are cleared, its source changes or it is
forgotten, so a commitment or question resolved in Radar or a meeting shows
while Today is open; the observation follows the hero and stops when it
changes. An unchanged result
leaves the state untouched and a failed load keeps the card as it was. A
white card (16 pt radius, line ring, soft shadow) opens with a green
`sparkles` kicker `BRIEF · WHAT THEY SAID LAST TIME` and the source meeting's
day · length, which together form `home-brief-open` (it opens the full brief,
as does a click anywhere else on the card); then that meeting's `VoiceStrip`
(`.card`, 8 pt) beside its named voices with their share, unnamed and folded
voices counted as "Others · n" (the strip reads them to VoiceOver), and one row
per person heard (`home-brief-person-<speakerUUID>`): a voice dot and the name
in ink in an 84 pt column, then the person's `lead` line (`MeetingBriefLines.Person.lead`:
the earliest still pending, else the earliest commitment or question, else the
first quote) with a quote in Fraunces italic between quotation marks and other
lines in SF, and below it the moment and status (`12:40 · still unresolved`,
`closed`, `open, due tomorrow`; no moment without transcript evidence). A row
opens the source meeting through the shared seek channel at that moment.
Without a previous occurrence the card reads "Nothing from a previous meeting
yet."; with one where nobody was attributed, "Nobody was heard last time."
(`home-brief-empty`).

The rest of today and up to three of tomorrow's events sit in a **Later today**
card (titled `Tomorrow` when the hero is tomorrow's; compact rows with
icon-only Brief and Record, same identifiers) under the brief card. That side
column, present whenever there is a hero so the card arriving never moves the
countdown, has three arrangements chosen by `HomeHeroLayout.arrangement(width:)`
from the proposed width alone, so the ticking hero is never measured against
alternative layouts: **wide** from 940 pt (a hero of at least 536 pt with the
172 pt countdown, a 44 pt gutter, the side growing from 360 to 552 pt),
**compact** from 640 pt, about a 1,000 pt window (a hero of at least 324 pt with
the 120 pt countdown, a 32 pt gutter, the side growing from 284 to 360 pt, so
crossing into wide keeps the side in place), and **stacked** below that, which
covers the 900 pt minimum window (the side under the hero, the countdown still
at 120 pt). `HomeAgendaSection` reads that same rule from its own width and
passes the arrangement to the hero (the countdown size) and the side column,
which leaves out a brief card with no lines while stacked: beside the hero the
empty state holds the column, under it the card would only push open work below
the fold. In a brief card narrower than the name column plus a 200 pt line
(`HomeBriefRowLayout`), each person's name moves above their line. Stacked, the
invitees wrap onto more rows instead of truncating.

When anything was recorded today or is still ahead, **Who spoke today**
(`home-who-spoke`, `HomeWhoSpokeToday`) closes the page under a line, after
open work and recent meetings, so it never pushes them below the fold: the
section title with a summary (`home-who-spoke-summary`, "2 meetings recorded ·
1 h 46 min · 1 to go", keeping only the parts that apply), then up to five
talkers from `TodayVoices.talkers` (you first, then most talk) as equal columns
(`home-talker-<identity key>`, three per row when narrow): voice dot, name and
minutes, a bar measured against today's longest talker, and below it the one
meeting's title, "N meetings", or "not named yet" for an unnamed voice. Under it
the **day axis** (`home-day-axis`, `HomeDayAxis`, 96 pt) lays out an hour ruler
padded half an hour around everything shown (at least five hours), each
recorded meeting's `VoiceStrip` (`.axis`, 10 pt) at its real start and length
with its title, minutes and voice dots (`home-day-meeting-<uuid>`, opens the
meeting), each upcoming event as an outlined pill with invitee dots and either
"in 44 min" for the next one or its start time (`home-day-upcoming-<id>`,
opens its brief), and the red now line with its `Now 3:15` pill
(`home-day-now`). `DayAxisLayout` keeps every title on one row with
the pill (measured, like the titles, in the fonts the axis draws them in): titles of meetings that started before now end before it, the rest
start after it. A title sits at its meeting when there is room; when the next
title or the pill is closer than its measured width, it ends just before them
and extends left into free axis space, but never back over the previous
meeting's mark. Titles that still collide are cut to one shared width, never
below the first word and an ellipsis, and each cut title then takes back what
still fits; next a title falls back to its minutes alone, and only then
disappears (its tooltip and VoiceOver label keep the full title). Recorded marks (strip or voice dots, whichever is wider) keep a
6 pt gap; a crowded one gives way to the left so nothing slides past now. Each
item hit-tests only its title row and its mark band, so a title set over a
neighbour's strip never steals that strip's click (D664). `LibraryModel.Action.loadTodayVoices` reads
`LoadTodayVoices` with today's agenda; HomeView sends it when the model bumps
`todayVoicesRevision` (today's meeting rows, their finished strips or today's
agenda changed) and, from the axis's minute tick, only while a meeting of today
is recording, an event shown has started or ended since the read, or the day
has turned, so captions never trigger a read. A failed read keeps what is
shown. **One page cast (D663)**: `State.pageCast` builds a `TodayPageCast`
(ApplicationKit) per render: the day cast first, then the hero's invitees (the
day read's `invitations`, every event of today with its resolved invitees,
recorded or not, so the hero keeps its colours while its event is being
recorded (D682); the same read resolves tomorrow's hero passed as `later`;
before that read lands, its attendees keyed by folded name), then the brief source, the shown to-dos' meetings and the pick-up rows,
each recast from its `VoiceStripSource` (the stored strip with every voice's
day identity key) with `page:` set to the tints claimed so far. The hero, the
brief strip, legend and person dots, the to-do provenance dots and the pick-up
strips and legends read it, so a person wears one hue across the page and two
named people share a hue only once all five are taken; with nothing recorded
today the invitees seed the page. Sidebar strips keep each meeting's own cast. The **Later today** card stays beside
the hero because it carries tomorrow and each event's Record and Brief buttons.
Between the agenda and that section, a divider leads to **Yours to do**
(`HomeYoursToDo`: defaults to `Mine` — confirmed/proposed `You` or unowned; an unconfirmed `ownerHint` that is not your name counts as Team; until every listed to-do's owner has loaded, or if that read fails, one unsplit "Open to-dos" list — with a compact `Mine` / `Team · N` pill (`home-todo-filter-mine`, `home-todo-filter-team`; `LibraryModel.State.todoOwnerFilter`, so the choice survives a resize or a visit to another page, and returns to `Mine` with the last Team to-do) when teammates have open items, showing up to five items per tab with their checkbox, each
saying who said it, "You said it" / "Marta said it" when the effective owner spoke the
evidence line and "You asked" / "Marta asked" when someone else did, beside
that voice's dot, then the source meeting (including its short date on recurring titles or meetings from another day) and the line's time; a chip names
`OpenItemSource.owner` only, never an unconfirmed proposal or hint (D687), amber when it
is you, with the weekday of its due date (its date once past); the row opens the meeting at that line. `CalendarAttendeeSource.upcomingEvents()` leaves out birthday calendars and declined events, then keeps one copy of an occurrence synced to several calendars (same title and time, plus the same invite ID or people, where a copy without named guests matches; meeting link, then attendee count, then ID), so Today, reminders and the menu bar agree, empty brief placeholders stay hidden even in wide layout, and the Automations toolbar button uses muted secondary styling with the real uncapped 14-day total count and a **Dismiss all** control (`settings-skills-dismiss-all`) that confirms with the exact count (`settings-skills-dismiss-all-confirm`, `settings-skills-dismiss-all-cancel`) and dismisses only the counted offers. When the newest-20 read is full and all of it is Team, the empty `Mine` says the latest to-dos are for other people instead of claiming nothing is assigned to you. A row whose
voice is an unnamed remote speaker adds a "Name S1" pill (`home-speaker-rename-<uuid>`) that opens a popover with
the speaker's first substantial line (`home-speaker-rename-quote`), the name stored for it after capture first when
one is still valid (`home-speaker-rename-suggestion`, D694; it is then left out of the candidates), up to six candidates (calendar attendees of the
meeting's time first, then remembered voices; the owner, case/diacritic duplicates and names already in the meeting
never appear; `home-speaker-rename-candidate-<n>`, with a small `home-speaker-rename-loading` spinner holding their
row while they load) and a free-text field with Save (`home-speaker-rename-field`, `home-speaker-rename-save`). Saving
goes through `RenameMeetingSpeaker` (spec 03): a name already used in the meeting, the owner's name, a speaker named
elsewhere since Today loaded, or a deleted meeting is refused in the popover (`home-speaker-rename-error`) and in the
sidebar's action error, and Today refreshes. `LibraryModel` owns the save, not the popover: closing the popover
never cancels it, a second click with the same name joins it, a different name is refused while it runs, and its refusal stays in `State.speakerRenames` for a reopened popover. A
saved name whose summary could not be rewritten says so in the action error. Unlike meeting detail, Today does not
offer to remember the person or voice afterwards; those offers need the detail's person chooser and audio check.
Saving any name removes that speaker's stored proposal.
`-seed-unnamed-todo` leaves the demo speaker unnamed, adds a named "Carlos" and has the summary name `S1`, and feeds
fixed calendar and remembered names through the same prioritization; `-seed-speaker-name-suggestion` stores "Nadia"
for it. The header links to Radar
with "N suggestions to review in Radar" when the review queue has any, else
"N more in Radar" when neither owner list fits every to-do) beside **Pick up where you left off**
(`HomePickUp`: up to three finished meetings from `TodayPickUp.rows`, ordering fresh unheard recordings from the last 48 hours alongside partially listened meetings by effective activity date `max(endedAt, playback.updatedAt)`, with older unheard meetings trailing newest first; a meeting heard to the end drops out. Each row shows
a play glyph, the title, "Tue · 51 min" within the last week or "Tue 15 Sep ·
51 min" before, the lifecycle badge, "stopped at 31:20" or "unheard", an
"N open" chip, the full-width `VoiceStrip` at `.resume` size (8 pt, the
unplayed part at 30%, 70% in dark so every tint keeps 3:1 against the track,
with an ink playhead where listening stopped; an unheard
meeting dims whole with no playhead) and the voices with their shares. The row
opens the meeting, which resumes where listening stopped; with meetings but
no row it says "Nothing left to pick up"; rows carry no
progress until positions load, and the playhead sits on the strip's own span).
`LibraryModel.Action.loadTodayWork` reads `LoadTodayWork` for the twenty newest
finished meetings' positions and the shown to-dos' sources
(`openItemSources(for:)`) once the meetings and open to-dos have been observed;
each part that fails keeps what is shown and a newer request cancels the older
read. HomeView sends it when the library leaves loading, the library revision or a shown to-do's meeting
strip changes (so renaming a voice renames who said it), on every return to
Today (positions are never observed) and when the window regains focus. The
review queue's count rides `refreshAutomations` with the automation count (on
Today's appear and focus and the sidebar's five-minute timer), and the sidebar
re-reads it alone (`refreshSuggestions`) whenever the library revision changes
and on entering or leaving Radar. Who
spoke today stays below these rows so the to-dos and pick-up rows keep the
fold. The week's totals live in Insights. `HomeView` renders
`LibraryModel.State` and sends the sidebar's own actions, with no `.task` or
`@State` of its own (the wide, compact or stacked arrangement belongs to `HomeAgendaSection`); its
`.onChange` handlers only send actions. The sidebar `Today`
destination (`library-home-button`) is selected for both the nil and
`.library` routes. Identifiers: `home-title`, `home-record`, `home-ask`,
`home-ask-field`, `home-ask-suggestions`, `home-ask-chip-<n>`,
`home-automations`, `home-upcoming-<id>` (+`-brief-`/`-record-`),
`home-upcoming-countdown`, `home-upcoming-invitees`, `home-brief`,
`home-brief-open`, `home-brief-person-<uuid>`, `home-brief-empty`, `home-todo-<uuid>`/
`home-todo-toggle-<uuid>`, `home-radar-link`, `home-recent-<uuid>` (a pick-up row, whose label
carries its progress and open count), `home-calendar-offer`,
`home-who-spoke`, `home-who-spoke-summary`, `home-talker-<key>`,
`home-day-axis`, `home-day-meeting-<uuid>`, `home-day-upcoming-<id>`,
`home-day-now`. The
showcase seed adds a fictional agenda (Google Meet, 45 min, weekly), fixed for
the launch so every refresh returns the same occurrences, plus last week's
event-linked occurrence of its weekly sync with three voices and two to-dos, so
the public Today screenshot reads lived-in without touching the operator's
calendar (near midnight the showcase and `-seed-brief` events compress
toward the launch so they stay in the launch day, `AppServices.fixtureTime`);
`-seed-brief-previous` adds an earlier occurrence of the
`-seed-brief` event for the brief card's journey; `-seed-today-voices` adds two
meetings earlier today, relative to the clock, for the talk totals and day axis,
and with `-seed-just-ended` a third that ended two minutes ago, under the now pill,
after 90 quiet minutes so its title has room on a 1024 pt screen; `-seed-pick-up`
saves a position at 3:20 in the demo meeting for the pick-up row's journey; the
showcase's sprint demo carries evidence for its three to-dos and a position at
4:40, inside its transcript; `-seed-wide-window` (disposable store only)
drops the test window's left clearance so the wide layout can be asserted. On a
1024 pt screen that layout still needs the sidebar hidden, so the journeys
collapse it with the split view's toolbar toggle, and `-reset-sidebar` (with
`-use-temp-store`, passed by every UI-test launch) forgets the saved split-view
frames at launch so a collapsed sidebar never carries into the next test.

## Views and flows

**LibraryView + LibraryModel**: `New recording` (⌘N), led by the three-strand mark in the button's on-ink colour (`PortavozMarkGlyph`, a Canvas over `PortavozMark.drawGlyph`), with a ▾ menu that holds `Import audio…` (`library-record-menu`, `library-import-audio-button`; the navigation list is destinations only), meeting rows titled without a leading ISO date (`MeetingRowTitle.display`, the date stays on the row's second line), FTS search with snippets, past meetings only, grouped This week (today included) and Earlier, each with its semibold title, "Wed 9 Sep · 31 min" and voice strip, with `Rename`/`Delete` (the agenda and open to-dos live on Today); the sidebar column is 200–360 pt wide (232 ideal), the list keeps 16 pt under the search field as a top safe-area inset with a zero content margin, because macOS 26 draws a negative sidebar margin and macOS 27 ignores `contentMargins` (D682), and takes its identity from the visible section keys so a newly inserted section never leaves the first header scrolled away, and "No meetings yet" appears only after the first read (D667), a Radar badge counting the suggestions waiting in its review queue (`library-commitment-radar-button-badge`), Recently Deleted restore/permanent purge, import progress/errors, and calendar briefs. The per-window model owns data, debounce, mutations, and effects through its narrow client; the SwiftUI views own rendering, native presentation, file picking/drop acceptance, and route binding. Library and Meeting Detail deletion plus Recently Deleted restore/permanent purge still enter through ApplicationKit use cases; launch cleanup uses the same purge boundary for tombstones strictly older than 30 days. Existing controls, navigation, and degradable filesystem behavior remain while scoped observations update only their owning sections. `library-search-field` provides a stable automation boundary for the real FTS/model wiring (`SearchQueryTextField` adds a clear control `library-search-clear`, Up/Down recall, filtered `.library`-scoped recent searches under `Recent searches`, and Settings › Data & privacy › `Search history` to toggle persistence or clear all saved queries; turning persistence off while saved searches exist prompts for **Turn off and clear**, **Turn off and keep**, or **Cancel**, and kept rows stay hidden from suggestions and recall while showing a kept-until-cleared caption until cleared or re-enabled). The query adapter expands a deterministic local English/Spanish meeting lexicon and StorageKit ORs complete language variants while keeping terms inside each variant conjunctive; `unicode61` folds Latin accents. Exact rows publish first. When Apple Latin embedding assets are already installed and capture is inactive, a shared ApplicationKit search actor appends bounded semantic paraphrase/cross-language hits from already-published vectors without downloading assets, writing the corpus, or replacing exact rank (D145/D197). Ask and Library share one typed readiness resolver; launch, searchable mutations, and capture completion wake the sole no-poll product writer, which uses the process coordinator and installed assets (D176/D178/D197). Search rows publish their exact timestamp through the shared one-shot seek channel before routing. While capture is preparing, recording, or processing, the main action becomes the red, identified `Return to recording`; while capture runs it also shows the elapsed time and the Import ▾ menu steps aside until Stop; browsing history cannot hide the live timer and Stop control or create a second session. UITests use `firstMatch` for to-dos because a meeting title also appears as the row caption.

**RecordingView + RecordingController** (full live pipeline):
1. `start`: `RecordingController` resets live visual state and sends callbacks
   to `ApplicationKit.StartRecording`. The use case samples settings, asks the
   private runtime to warm the mic while engines load, atomically calls
   `MeetingStore.beginRecording` for the `recording` shell and pending
   `<channel>.partial.caf` assets, then invokes source start. The runtime owns
   the concrete mic (+system tap on 14.4+), `RecordingSession`, bounded live
   feeds, and recording-scoped Parakeet attachment per channel; captions return through the callback to
   **CaptionCoalescer**. A no-file startup failure rolls back only the empty
   shell; staging or published evidence preserves it as `needsAttention`
   (D37/D49).
2. Live: captions in LazyVStack with **reader-owned live follow** (direct scroll pauses indefinitely; incoming rows preserve the reader position and remain fully sharp; only the identified "Jump to live" action resumes follow); **live voice pills** (S1/S2 — streaming diarization with dedicated instance + `LiveSpeakerLabeler`, spec 03: closed rows split/label by voice as each 10 s window arrives; the first child preserves the source ID, later children are fresh; "Others" ("Otros") while no coverage; the microphone and voiceprint matches read "You" ("Tú")); translation picker →es/→en (Translation framework; translates closed rows, and the open row once it has enough language evidence); **signal-driven rolling monotonic summary** (one 40-second-minimum coordinator; ≤32 oldest unseen closed rows and ≤6,000 characters per cycle → stack → collapse >6,000 characters → atomic render; never shrinks — `LiveSummaryPolicy`) using the independent summary-output policy, never the transcript hint. D120 callback health crosses the same application callback boundary: if remote frames stop while mic frames continue, the full view and compact HUD show a non-dismissible reconnecting warning, the tap rebuilds in place without stopping the microphone, and a recovered confirmation clears after five seconds. D123 promotes a localized Stop action only after two continuous stalled/recovering outage minutes because the call may have ended, and the outage itself never stops capture (only D604's quiet-call countdown does); a terminal tap failure instead tells the user to stop and start a new recording on both surfaces. D121 adds dynamic preparing/available/failure state: a cold model hot-attaches during the same recording, then enables captions and speaker hints without replaying an unbounded backlog. D131/D142 keep the live merged projection clean when speaker output returns through the mic: within a bounded twelve-row window, direct system/room speech replaces matching microphone bleed in either callback order; one-word and sequential acknowledgements remain, while overlapping exact two-word and contiguous rolling-edge copies are rejected. D174 makes the separate presentation-only projector own a 150-source-row tail before it forms readable paragraphs for microphone or stable same-voice rows, but never generic `Them`; a stable remote sentence that has not ended continues across one microphone backchannel of 1–2 words and at most 1.5 s, and the row it grew stays the active, followed row; raw IDs and downstream consumers remain unchanged, and the controller still retains the complete transcript through Stop. D133 keeps split lineage stable for Companion evidence, translation caches, and rolling-summary admission. Live translation exposes waiting, deliberate-download, unsupported-pair, and execution-failure states; the waiting banner yields to the terminal live-caption failure banner when captions cannot arrive, execution errors stay visible during the automatic retry backoff, and late framework responses are fenced to the task's full source-target pair. D128 resolves every closed row to an explicit source-target pair from persisted per-turn language or a conservative local fallback, leaves target-language and uncertain rows as spoken, never asks Apple Translation to auto-detect the source, scopes consent to the pair, and clears all target-dependent state on a picker change.
   SwiftUI scroll phases are the reader-intent signal; programmatic recentering
   does not emit it. Unsupported translation
   lanes remain original-language handled passthrough, so later supported lanes
   continue while the banner reports partial support.
3. `stop`: flush and close writers → validate/hash/measure each CAF → atomically
   rename staging files without overwrite → one `installCapturedSnapshot`
   transaction for `captured` + finalized/missing assets + provisional live
   cast/transcript/context/Apuntador + the exact initial diarization job →
   enter `done` and open detail → process-scoped worker diarizes and atomically
   replaces the provisional cast → optional summary in the independently
   configured language → persist `ready`. The title (configurable
   `TitleTemplate`: `{date} {time} {seq} {weekday}`, ISO-first) is assigned at
   start, so sequence follows start order. `Meeting.language` is set only when
   all segments are homogeneous; mixed/unknown remains nil. Audio with no
   captions, a failed job admission, or later required-work failure remains
   discoverable as `needsAttention` rather than being deleted. A publication
   collision keeps its staging file and also becomes `needsAttention` for
   launch recovery. If the first full snapshot is rejected, D127 repeats it
   exactly once, then degrades through core live content, finalized audio plus
   durable transcription, and canonical needs-attention projections. Every
   accepted path keeps the meeting discoverable and never invents Companion
   provenance.

Normal Stop now uses the durable process path (D39–D43). The active Start
session owns one utility-priority voiceprint future after reservation and feeds
that same value to both live diarization and the exact initial operation. After files publish,
`installCapturedSnapshot(..., enqueue:)` atomically installs captured
assets/live transcript/notes/cards and that first job. Stop enters `done`
immediately after the commit and kicks `PostCaptureProcessingSupervisor`, so
the detail opens while attribution and optional summary continue. A failed job
insert rolls back the snapshot. `ApplicationKit.StopRecording`, not the view or
controller, owns D127's exact retry and bounded degradation ladder and never
deletes finalized audio.

Process launch creates `RecordingRecoveryCoordinator` outside the view
hierarchy. It seeds only the temp-store UI fixture and enters
`ApplicationKit.RecoverInterruptedMeetings`, which recovers expired leases,
filters non-ready meetings, rechecks live-capture activity per candidate, and
owns recovered-asset/lifecycle/failure policy. The private app filesystem
adapter scans configured and fallback roots and revalidates staging-only or
final-only CAF evidence off the main actor. Missing files are explicit;
staging plus final or duplicate-root evidence is preserved as
`capture.recovery.ambiguous` without overwrite or deletion. The coordinator
also repairs a stale content-bearing `recording` shell in one pass: it marks the
shell with canonical `capture.publication.failed`, installs only validated
asset evidence, and lets StorageKit derive `ready` when the existing transcript
and complete assets satisfy the aggregate invariant. It never replaces that
transcript or waits for a second launch (D127). A preserved `capture.*`
meeting that already holds transcript segments and no pending asset goes to
lifecycle reconciliation instead of capture-shell recovery. The coordinator
maps typed issues to OSLog and one broad invalidation. Only after the awaited pass does `PostCaptureProcessingSupervisor` invoke
`ApplicationKit.ProcessPostCaptureJobs`. The workflow serially owns
transcription, diarization, and summary claims; lease heartbeats; exact input
fingerprints; cleanup, attribution, and dependency admission; provenance;
retry/cancellation outcomes; terminal action and engine-release timing; and
the next scheduled wake. Its public store/capability ports, configuration
snapshots, progress events, issues, and request/result envelopes live in a
separate ApplicationKit contract owner; executable policy retains private
dependencies in the workflow implementation. Intentional workflow cancellation
returns the owned job to pending through the ApplicationKit store
port before emitting a `suspended` telemetry outcome. StorageKit clears its
lease and refunds the claim attempt, and the current drain invocation stops
before claiming more
work; a crashed or otherwise lost worker instead leaves `running` evidence
whose lease expiration is recovered at launch. This preserves the bounded
retry budget and makes suspension distinguishable from worker death
without adding a poll. `AppPostCaptureProcessingCapabilities` retains
recording-path resolution, filesystem checks, concrete Parakeet/pyannote and
summary-provider construction, language/vocabulary preferences, Shortcut
invocation, and idle engine release. The supervisor only coalesces kicks,
maps content-free events to telemetry, and schedules the ApplicationKit wake
policy's date. Healthy overdue deadlines request immediate recovery. After a
claim failure, the owner retries without reading the persisted deadline, so
unscheduled pending work cannot stay dormant behind a later or missing date:
five seconds, doubling per consecutive failure up to one minute, reset by a
healthy drain. The audio-import queue uses the same policy after a
non-cancellation drain failure and clears its storage error once a drain claims
again. Both owners keep their
existing generation fences, wake cancellation and coalescing, without idle
polling or changing intentional suspension. Optional initial summary-provider
discovery runs only after recovery
and durable workflow resume, so a local Ollama probe cannot delay finalized
audio or transcript recovery. The user's post-meeting Shortcut runs after terminal
derived work, including
transcript-only completion when summary is unavailable; temp-store launches
suppress real host Shortcuts (D50).

Each actual durable summary model attempt begins only after the workflow has
validated its meeting, request, provider, and recomputed operation fingerprint.
Immediately before the provider call it snapshots content-free provider/model,
job ID/attempt, recipe, output-language, and transcript-revision metadata. Its
successful `GenerationRun` is required by `SummaryArtifact` and commits with the
summary/actions, job success, and lifecycle reconciliation under the existing
lease/revision fence. Post-attempt provider/publish failures are recorded as
failed runs; task cancellation, lease loss, and superseded input are cancelled
runs. Both are best effort so diagnostics cannot mask durable retry policy.
Provider unavailability and pre-attempt supersession create no run. The
temp-store processing fixture identifies its deterministic provider/model and
exercises this same production path in the durable-resume XCUITest (D63).

**MeetingDetailView**: header with the date line and the title (rename from the title's context menu or the toolbar's More menu), the Voices table (D655; rename from a row's context menu, capturing values on open — alert-dismiss niled state and rename was lost), chips "Sugerir nombres ✦" with evidence and independent dismiss controls, versioned summary with regenerate (explicit es/en choices persist in the new immutable snapshot), lazy transcript, checkable action items. Summary setup failures are typed: unavailable Apple, missing Ollama selection, missing MLX download, and local-engine failure open an actionable alert whose recovery button opens the native Settings scene at the exact Intelligence category instead of ending in a generic error (D72). The `Recording needs recovery` card states that finalized audio is safe and sends the user to `Refine saved audio`; Refine creates a reviewable draft and never replaces the current transcript until explicit Apply.
- **Commitment confirmation (D239):** a separate section renders only pending
  newest-summary candidates with current source evidence. Every candidate has
  its own source seek, dismiss, and bounded defer choices; bulk actions cannot
  hide evidence. `Review and confirm…` opens an editor for wording, the local
  user, one exact canonical participant, or no owner, plus an optional user-
  entered date. The action is disabled for stale or missing evidence. The
  section owns transient editor and progress state only; its immutable values
  and explicit intents route through `MeetingDetailModel`,
  `MeetingDetailCoordinator`, and
  `ManageMeetingCommitmentInbox`. The UI neither imports StorageKit nor infers a
  person or deadline. The three ownership states remain distinct after
  persistence and portable replay. All controls have stable accessibility
  identifiers and a dedicated disposable `-seed-commitment-inbox` fixture
  verifies the English and Spanish journey without changing the default seed's
  identity behavior.
- **Global Commitment Radar (D241/D266/D269):** Library exposes one dedicated
  Radar route with explicitly separate **Confirmed**, **To review**, and
  **Quality** modes. A
  per-window `CommitmentRadarModel` maps owner,
  due-date, and activity filters to a narrow ApplicationKit client, fences stale
  async responses, and switches presentation-only grouping between canonical
  owner and exact source meeting without reloading. Cards expose bounded source
  and lifecycle counts, optional details, and the first exact meeting link; the
  shared typed route opens that durable source. Generated candidates remain
  suggestions until explicit confirmation, either in Meeting Detail or from the
  separate **To review** mode (D679).
  The view imports neither StorageKit nor Intelligence, and project/topic
  grouping is unavailable until a canonical entity exists. Stable identifiers
  and the disposable
  `-seed-commitment-radar` fixture verify filtering and exact source navigation
  in English and Spanish. D266 preserves that confirmed page while loading the
  D265 generated-work queue into independent state. The Confirmed / To review
  / Quality tabs sit in the title bar beside "Radar", as in Ask (D678); the page
  title is "Commitments". To review opens on columns by due date (D680):
  `CommitmentDueBoard` puts open confirmed commitments with a due date (the
  `.overdue` and `.dueFromToday` Radar filters, read apart so an overdue
  backlog cannot crowd out today; Overdue's count is the read's exact total)
  and suggestions deferred with Review
  later whose revisit date has not come (`LoadUpcomingCommitmentReviews`) into
  Overdue, Today, one column per later day of this calendar week that has
  work, Next week, and Later only when it has work. A confirmed chip is solid
  with a filled owner dot, a put-off suggestion dashed with an open dot; owners
  are "You" or the person's name, tinted by a cast of the board's owners. Today
  sits on the present's red well. A confirmed chip opens Radar focused on that
  commitment, where Due date, Done and Restore live; a suggestion chip opens
  its meeting at the first current evidence line. Columns share one width in
  balanced rows (`CommitmentDueColumnsLayout`, 116 pt minimum) and show at most
  six chips plus "+N more". The board is read after the review page, beside
  the rows' voices, again after every review decision and when the calendar
  day turns (`NSCalendarDayChanged`), and a failed read keeps the last board. Under
  "Suggestions, not commitments" each row leads with the task in the serif, an open ring in the
  tint of who said it, "Marta said it", a sparkles "Owner: Ilarion?" chip when
  the queue suggests a person, and "meeting · day"; below sit the meeting's
  voice strip with every previewed evidence moment drawn as a mark and up to
  three time codes (each seeks to its line; "+N" counts the rest, including
  truncated ones). **Confirm**, **Review in meeting**, **Later** (Tomorrow /
  Next week) and **Dismiss** follow. Confirm opens Meeting Detail's own
  confirmation editor with the suggested owner preselected and the meeting's
  linked people as choices, and writes through the same inbox boundary
  (D679); it is disabled unless the source evidence is current. One decision
  is written at a time: the row buttons and the editor's Confirm stay disabled
  while another decision is being written. Who said it
  and the strip load after the page through `LoadCommitmentReviewVoices`, the
  corrected-transcript attribution Ask uses: every row on a fresh load, only
  rows not yet read after a decision; a failed read keeps the last voices and
  never holds the list or a decision. Review in meeting seeks to the first
  current evidence line; stale/unavailable evidence opens without a false
  exact-focus claim and shows its existing stale or unavailable label.
  D269 observes the first real review-card appearance through an idempotent
  ApplicationKit use case; dismiss/defer retries that observation first, but a
  failed advisory write never blocks review. The independent Quality request
  returns only aggregate rolling 90-day scorecard values to SwiftUI—never owner
  tokens, observation identities, source IDs, or meeting content—and explicitly
  labels them private and advisory. No metric can mutate a candidate, schedule
  a reminder, automate a decision, or approve a serving threshold.
- **External App Entity focus (D325):** the same per-window Radar model accepts
  a typed canonical-person or exact-commitment focus without turning it into a
  durable filter. Person focus temporarily uses that exact owner across all
  due/activity states; commitment identity takes precedence over all prior
  filters. A visible banner names the current item/person when available and
  exposes identified **Show all** to restore the window's preserved owner,
  due, and activity selections. The focused storage read remains bounded and
  does not hydrate unrelated Radar roots.
- **Durable Radar actions (D256):** each confirmed card can change its due date
  or be completed, and each completed card can be restored. The window model
  serializes one mutation, preserves the visible page on failure, and reloads
  its bounded query after success. `ManageCommitmentRadar` owns event identity,
  timestamp, and the append-only transition; SwiftUI never writes StorageKit or
  invents source history. Reminder snooze remains outside this surface because
  it must not alter the commitment due date.
- **Commitment review queue (D265–D266):** ApplicationKit exposes one
  read-only, clock-sampled request for either the whole library or an exact
  bounded meeting set. It returns only pending evidence-backed generated work,
  carries explicit root/evidence truncation, and may suggest an owner only from
  an exact canonical person link. The evidence rows are a preview; confirming
  from it reuses Meeting Detail's editor and boundary, which re-validate the
  complete source (D679). The whole-library read is composed only in Radar's visually distinct
  **To review** mode through the existing inbox mutation manager; it does not
  add pre-meeting composition, reminders, sync, export, CLI, or MCP behavior.
- **Commitment reminder delivery (D257–D264):** the lower layers
  distinguish commitment truth from local delivery state through a due-date-
  fenced current projection and immutable schedule/present/snooze/dismiss/
  cancel history. ApplicationKit now owns one fail-closed reconciliation over
  a complete-count bounded page and a content-free idempotent scheduler port.
  Matching schedules are reasserted after relaunch, stale active delivery is
  cancelled, changed due dates replace the schedule atomically, and terminal
  user decisions never rearm themselves. The macOS executable now provides a
  `UserNotifications` adapter that distinguishes pending from already-delivered
  requests before upsert, removes both locations on cancellation, uses generic
  localized copy plus content-free identity/date metadata, and exposes an
  explicit authorization request without invoking it during reconciliation.
  Already-delivered requests append durable presentation history rather than
  alerting again. `AppServices` now owns one process-wide reminder model. Launch
  checks authorization without prompting; only the explicit Radar **Enable
  reminders** action requests it. Authorized state reconciles on launch and
  after successful Meeting Detail confirmation or Radar lifecycle/due-date
  mutations. Bursts coalesce into one active pass plus one rerun, with no
  polling timer. Radar presents not-determined, denied, active, reconciling, and
  failed/retry states. Disposable UI-test stores use an in-memory notification
  center, so the real Mac permission and Notification Center remain untouched.
  The native notification category and delegate are installed before launch
  finishes. Foreground delivery and a default alert tap decode only stable
  identity/date metadata and call an ApplicationKit workflow that records one
  `present` transition only when both the active scheduled time and source due
  date still match. Repeated delivery is idempotent; replaced, terminal,
  missing, malformed, and chronologically impossible input cannot revive work.
  A default alert tap then follows the shared process route to Commitment Radar
  and activates Portavoz. The category additionally offers one background
  **Remind me in 15 minutes** action. It forwards only the same opaque metadata
  to an ApplicationKit workflow, which records exact presentation plus snooze,
  preserves the confirmed due date, ignores stale/repeated responses, and
  signals process-owned reconciliation without opening the app. Clearing a
  native alert is also observed through the category's custom-dismiss callback.
  ApplicationKit records its exact delivery plus terminal dismiss while the
  schedule and due-date fences still match, so relaunch cannot silently rearm
  it; the delegate neither activates Portavoz nor accesses StorageKit. Review
  queue composition is limited to post-meeting global review; external-sync
  mutation signals remain absent.
- **Summary sources (D87):** the overview tab renders compact localized
  timestamp buttons only when its typed claim matches the current transcript
  revision and every ordered segment link remains live. Selecting a source
  focuses that exact transcript row and seeks retained audio without starting
  playback; when waveform preparation is still running, the view retains the
  exact pending seek and applies it as soon as the player is ready. Text-only
  transcripts own a `ScrollViewReader` so the same action focuses without
  moving the header or summary. Revision mismatch shows a stale explanation;
  any missing/tombstoned/null link shows unavailable and exposes no partial
  jump. Stable source, transcript-row, and current-playhead accessibility
  identifiers protect the navigation in both app languages.
- **Claim review (D88, D660):** a current evidenced overview adds a review menu
  (`summary-feedback-menu`) to the summary's gutter menus, with Add/Edit
  correction and a checkable Mark unsupported item; the privacy note is their
  help text. Once an assessment exists it shows under the overview's sources
  ("Your correction" with its text, or "Marked as unsupported") with a Clear
  button, kept visibly separate from generated Markdown. The correction sheet explains that
  text stays on this Mac unless the user explicitly exports a `.portavoz`
  bundle, enforces the 2,000-scalar bound, and saves through a
  `MeetingDetailModel` action/effect instead of touching StorageKit from the
  view. Clear removes the visible assessment and physically erases correction
  text while retaining its nonsensitive tombstone. Native selected state and
  distinct editor/status/value accessibility elements preserve keyboard,
  VoiceOver, and EN/ES XCUITest reachability.
- **Decision sources (D89):** when a rendered summary section owns typed
  decision evidence, each Markdown bullet remains visually intact and its
  compact source timestamps render directly beneath that bullet. The source
  uses the same revision/current/unavailable resolver and focus-without-autoplay
  behavior as the overview. Stable section/bullet/evidence accessibility IDs
  make the exact relationship testable without matching localized headings;
  sections without typed evidence keep the original whole-body renderer.
- **Action-item sources (D90):** each to-do keeps a separate immutable
  evidence aggregate keyed to its checkbox identity. Compact source timestamps
  render beneath the matching task and reuse the same revision,
  current/unavailable, transcript focus, and no-autoplay behavior as overview
  and decisions. Toggling completion does not move or rewrite the source.
  Stable task/evidence accessibility IDs keep this relationship testable in
  both app languages without matching generated task text.
- **Confirmed people (D86):** accepting a manual, transcript/calendar, or
  encrypted-voice name may surface a separate `person-remember-offer`; neither
  the name action nor its evidence auto-links a human. `MeetingDetailModel`
  first sends `findCanonicalPeople`. With no exact normalized candidates, the
  user's Remember click atomically creates a distinct person and links the
  observed non-user speaker. Any candidate opens a second confirmation dialog
  with one explicit existing-person choice per match plus “Create a separate
  person.” Successful links reconcile Spotlight and render a checkmark plus
  the localized “Linked to a remembered person” accessibility value. The
  app does not expose this action for `Me`, never couples it to VoiceGallery,
  and carries a link to a fresh Refine speaker only through the speech-overlap
  rule of D698 (spec 03); any other fresh speaker needs a new confirmation. Existing
  VoiceGallery checks run off MainActor; disposable UI launches treat that
  sensitive store as empty rather than reading the host file or Keychain.
- **Refine (D7/D35/D47/D73/D130 in-app)**: `ApplicationKit.RefineMeeting` prepares only required Whisper and re-transcribes retained non-silent channels (+vocabulary), then applies microphone noise/bleed filtering and requests only best-effort pyannote diarization; live Parakeet is never a prerequisite. `TranscriptLanguagePolicy.automatic` never supplies a complete-channel hint, even when previous aggregate metadata appears homogeneous, so every actor/segment keeps the language Whisper recognizes. The per-meeting "Re-transcribe in Spanish/English" choices are explicit fixed recovery operations, and neither stale meeting metadata, app UI, nor summary language is ever a transcript fallback. The use case returns a **DRAFT with comparison sheet** (segments/speakers/speech coverage/sample + red warning if it covers < 50% of current speech) and its source revision — **nothing is applied without "Apply"**. The running control becomes an explicit cancel action; cancellation leaves the current transcript untouched and does not permit a replacement heavy run until the old engine exits. `RefineService` is keyed by MeetingID outside the view hierarchy, so switching meetings does not lose a running pass or draft, and run IDs prevent stale completion from overwriting newer state. The app freezes the selected Whisper descriptor for the run and derives content evidence from finalized v6 checksums after a size check or by locally hashing legacy audio. One content-free composite transcript attempt covers every non-silent channel. On acceptance, `ApplyRefinedMeeting` atomically installs that successful run, links every new segment, installs homogeneous language (including `nil` for mixed/unknown), cast, transcript, and next revision; a stale/discarded draft creates no success record. Begun transcription failure/cancellation is standalone best-effort provenance. Apuntador refresh runs only afterward with the accepted revision. It derives per-turn language, creates exact card/run artifacts, persists current terminal attempts best effort, preserves prior cards on incomplete work, and replaces a complete snapshot plus links atomically; persistence failure warns without failing the transcript. Meeting Detail submits the accepted draft's exact speakers/segments to the existing `RegenerateSummary` use case under the independent current recipe/output policy, while scoped observations publish the committed transcript and preserve older immutable summaries. **Chip "Summary looks thin"** (`ThinSummaryPolicy`, pure): meeting ≥ 20 min with summary < 900 chars, or ≥ 40 min with 0 action items, where the length is wall-clock time capped at the end of the last transcript segment → offers a Detailed regeneration on the selected engine in one click (FM contract: suggestion, never automatic).
- **Share a recap** (FEATURE-003/D136): the first item of the export menu,
  enabled only with a summary. `ApplicationKit.RecapComposer` builds the
  draft purely from meeting, cast, and summary — it never receives transcript
  segments — and `MeetingRecapSheet` opens it for review: audience (everyone
  or one participant, whose own commitments lead), channel (email plain text,
  Slack mrkdwn, or Markdown), an editable subject and body, `recap-copy`, and
  a `ShareLink`. Picker changes never overwrite edited text; they are held
  until `recap-redraft`. Open commitments are re-rendered from the library's
  real done state with owners from the cast, and section labels follow the
  SUMMARY's language rather than the interface's. Nothing is sent from the
  sheet: no credential, no gateway, no egress event.
- Export (D105): Markdown / PDF (pure CoreText, compiles for iOS) / **Secret
  Gist** with explicit off-device confirmation and gateway-enforced
  meeting/document metadata. All three load one coherent meeting snapshot
  through ApplicationKit; SwiftUI does not render the canonical document, read
  the publishing credential, or construct the publisher/network gateway.

**SettingsView (⌘,)**: Language (use system language or force English/Spanish, saved in `@AppStorage("app-language")`, applies `\.locale` live to `ContentView` and `SettingsView`) · Audio & Intelligence language policies (`transcriptionLanguage` in Audio & transcription: "Auto-detect" / "English" / "Español" for recognition only; `summaryLanguage` in Intelligence: "Meeting language" / "English" / "Español" for generated output only) · capability-aware Summary engine selection whose localized recommendation action is prominent and whose unavailable Apple state names Ollama/MLX recovery · embedded MLX profile rows (`settings-mlx-select-*` with the selected trait, `-download-`, `-pause-`, `-resume-`, `-cancel-`, `-delete-`) rendered from the app-scoped `MLXModelLibrary`: titles name their memory tier ("Compact (8 GB+)" … "Maximum (64 GB+)"), weights above 45% show a high-memory post-capture warning (`settings-mlx-migration-banner` / `settings-mlx-switch-recommended` when active) and above 55% block new downloads, an active model above the live cap says "Live answers need Compact" while Compact is not installed and `companionAnswersAvailable()` finds no other live answerer (`settings-mlx-live-needs-compact`), a not-downloaded choice stays pending while summaries keep the active model, and disposable automation keeps both selection keys in the volatile argument domain; `-enable-mlx-download-fixture` (temporary store only) installs Compact and parks any other download at a quarter so XCUITest exercises pause/resume/cancel without network · proactive Whisper Turbo/Compact rows with select/download/retry/delete, background preparation progress that says download occurs only when needed, stable `settings-whisper-*` accessibility identifiers, and full catalog-integrity verification before any model is shown as downloaded (D71/D113). Whisper artifacts live under user Application Support rather than either app bundle, so Dev reinstall and normal application updates preserve them · Audio (always-on call-safe raw capture status, preferred mic with visible fallback, capture mode auto/app/system and disclosure of scope; no VPIO/AEC recording toggle, D125) · Recordings (configurable folder with migration and progress) · Titles (template with help popover of tokens, insertable chips, `Reset` button, and live preview) · Vocabulary (list editor: Enter adds, − removes; below it, "Learned from corrections" lists each learned `wrong → right` rule as verbatim text with a − button, `settings-learned-correction-<wrong>` / `settings-learned-correction-remove-<wrong>`, observed through `LearnedVocabularyLibrary` so remember and remove show at once; spec 02) · My voice (enroll 12 s / delete — destroys file+key) · Apuntador activation/status (the bundled detector is enabled with or without Apple Intelligence; without it, cards show the question only unless a provider answers) · External model BYOK (endpoint/model in defaults, key through the async application secret boundary into this-device-only Keychain, answer-provider opt-in disabled until everything and the Apuntador classifier are available; a remote `http://` endpoint shows an inline HTTPS notice, `settings-byok-endpoint-insecure`; deleting key turns it off — spec 04) · GitHub (same injected secret boundary) · explicit local redacted support export in Data & privacy (`settings-export-diagnostics`, D76) · whole-library Markdown backup with the native `NSOpenPanel`, visible progress, localized complete/partial/fatal status, bounded bookmark access plus a private publication/failure journal, and no Store or IntegrationsKit coordination in SwiftUI (`settings-export-all-button`, `settings-backup-progress`, `settings-backup-status`, D99/D180–D189). A one-shot app route lets any feature open an existing or new Settings window at an exact category (D72). `AppServices` is the sole app constructor of PlatformKit security and permission adapters; onboarding renders permission state and invokes app adapters rather than importing AVFoundation or EventKit.

## Portable settings contract

The version-one `portavoz-settings` envelope accepts only `format`, `version`
and `settings`. Settings use six semantic allowlisted keys rather than a dump
of the app preference domain: interface/recognition/summary language,
menu-bar visibility, title template and vocabulary. A 1.x file may also carry
the three retired dictation keys (`dictationLanguage`, `removeFillers`,
`replacements`); import skips exactly those and export never writes them.
Other unknown settings, future versions, wrong scalar types, nulls, NUL text and
out-of-bound content are rejected. The whole file is bounded to 1 MiB and each
text value to 64 KiB. Exported vocabulary may contain user-authored text; this
is not a redacted support artifact.

Preparing a review performs no writes. Incoming vocabulary merges with the
existing collection; non-conflicting local entries remain. Merged vocabulary
terms determine whether a collection changed, not JSON key order, whitespace or
Unicode escapes. Empty or equivalent imports preserve the original stored text
and show the no-change status without offering Apply. Other incoming values
replace only their own key.
The write adapter rejects a changed portable snapshot or active capture before
any preference mutation. It preserves unrelated preferences and startup overrides;
an explicit production import supersedes only its changed keys' overrides.
Temporary composition changes only volatile preferences. Settings → Data & privacy
offers explicit Export/Import preferences actions. Native panels choose one JSON
document; cancelling file selection performs no write. The review shows full
current and resulting values, including merged collections. Apply rechecks the
portable snapshot and recording activity synchronously at mutation.
The sidebar observes the app-language preference directly and passes its value
to shared localization for row titles, hints and category filtering. Prelocalized
strings do not inherit SwiftUI locale invalidation by themselves. Updating the
language preserves the current category, query and review rather than remounting
Settings. The live UI check targets the selected sidebar button, not the General
pane title that is absent while Data & privacy is open.
Stale/capture failures keep the review open with an actionable explanation;
Cancel/Escape discard it. Late file reads cannot reopen a cancelled review.

File IO runs off MainActor. Reads are bounded at the open descriptor, reject
final symlinks and non-regular files, and never wait on a named pipe. Private
same-directory staging publishes an owner-only export atomically; it does not
claim disk-flush durability. No network operation or permission request is part
of transfer. The native-panel bypass requires both temporary-store composition
and the explicit settings-transfer fixture flag; ordinary launches ignore it.

## Verified in real world (Jul 2026)

Multiple real meetings retained audio and stable TCC permissions between
updates; a 30-minute recording survived a device change and a Refine incident
recovered without loss. The former VPIO/AEC path reduced speaker echo but later
interfered with real Sequoia and Tahoe calls; D125 replaces it with raw
call-safe capture, pending the explicit cross-OS A/B in `docs/GAPS.md`.

## Additional as-built note

**Audio-first Meeting Detail:** the synchronized player drives the
**page transcript** (since D658 the spoken line scrolls the meeting page while
audio plays; `FocusedTranscriptView` remains the live caption viewport, where
the newest line stays near the bottom and surrounding lines fade, shrink and
blur; its explicit vertical/no-indicator initializer and built-in
vertical scroll-view coordinate space preserve the same behavior across the
current and next SwiftUI SDK signatures without sharing a generic
named key with the visual-effect closure, and its fade/scale/blur values cross
`CGFloat`/`Double` boundaries explicitly),
click-to-jump on the whole line (with audio, a click on the words seeks
instead of selecting them, because selectable text swallows clicks on macOS;
without audio the text stays selectable), the channel-colored waveform
scrubber with compressed dead time,
clip marks, skip-silence, speed and per-speaker playback. `MeetingDetailModel` owns
one playback-preparation attempt per recording directory, cancellation retry,
compression state, session invalidation, and clip-export effects.
`ApplicationKit.PrepareMeetingPlayback` resolves current channels through an
injected port, constructs one `MeetingPlaybackSession`, derives the bounded
waveform off the main actor, and configures silence and microphone-turn ranges.
Before it runs, the app adapter calls `ReconcileMeetingAudio` off the main
actor, best effort, so leftovers of an interrupted compression roll forward
without the Compress button; a folder with nothing to heal costs one directory
listing. The app adapter owns the configured recording root
and canonical channel-file lookup. `AudioPlaybackKit` retains AVFoundation playback, Accelerate waveform
analysis, AAC encoding, and mixed-range export. SwiftUI owns the transport
controls, waveform drawing, and native save panel only. Compression operates
on every lossless channel as one failure-safe batch: existing canonical outputs are
never replaced, staged outputs are removed on failure or cancellation before
publication, and no original is removed until all outputs are published. Already-compressed imports
stay byte-identical and are not offered compression. The shared compression-admission
port keeps durable import copies protected until successful import completion,
including failed/cancelled Retry sources and trash/restore. Its Store read fails
closed for missing, inconsistent or aliased authority. Playback stays available
while compression is hidden; core/job updates refresh permission without
replacing the session or waveform, and the backend rechecks before codec work.
Playback preparation itself does not await the optional post-publication
refresh. The existing directory-keyed view task first delivers incoming citation
and transcript seeks, then awaits the explicit refresh with the same model
cancellation, generation, directory and session fences. No new task is retained.
The directory-owner query is indexed. The observation consumer still awaits
each permission refresh inline, so a slow read can delay later review sections;
generation fencing discards stale results without coalescing queued updates.
A successful conversion invalidates and rebuilds the session from current files. Without readable
audio, the healthy transcript remains a normal text-only list. The same
carousel also runs during live recording, but D129 gives it a separate visual
policy and reader-owned follow state: direct user scroll disables automatic
following indefinitely, browsing rows stay fully opaque/unscaled/unblurred,
and only `recording-jump-to-live` resumes the wider, gently bounded live focus
treatment. SwiftUI scroll phases detect reader intent; programmatic
recentering does not claim it. Audio
import remains the `ApplicationKit.ImportMeeting` path and preserves automatic
mixed-language recognition. The Library menu defers its existing application-modal
`NSOpenPanel.runModal()` to the next main-queue turn so menu tracking can return
before presentation. A view-owned pending flag prevents overlapping requests and
is released for every native response; only `.OK` submits selected URLs through
the unchanged import boundary. The real picker journey cancels and reopens the
chooser before importing a bundle, preserving original bytes and queue absence
on cancellation. Native selection, modal keyboard admission, and all original
import assertions remain in place. The UI runner declares each owned case as
user-requested process work while still allowing idle system sleep, and releases
that activity after all cleanup through a function-wide defer. It grants no native
input authority and changes no acceptance floor or runtime ceiling. Known action
buttons and scale transcript titles use their concrete accessibility roles with
framework identifier matching; generic field aliases and absence proofs remain
unchanged. `make test-ui` covers the player, highlight,
compression action, and clip-export button; preflight closes stale app
instances before XCUITest.

**Stateless waveform derivation (Band 4F/D84, Jul 2026):**
`Waveform.generate` reads the available microphone/system sources, partitions
their shared timeline into the requested bucket count, and computes each
range-aligned channel peak with Accelerate `vDSP_maxmgv`; the final bucket
consumes the exact remainder. It returns one normalized bucket sequence with
the dominant source but writes no cache or sidecar. On a copied real 55.9-minute
dual-channel CAF source, first wall/CPU is 109.25/94.81 ms and 20-run repeat p95
is 70.11/71.33 ms, down from 761.75/767.43 and 747.53/754.79 ms while preserving
the exact result fingerprint. Replacing the source changes the result without
an invalidation protocol. D84 therefore rejects a persisted cache at the
measured scale.


## Meeting Detail scale baseline (Band 4A, Jul 2026)

`AppServices+ScaleBenchmark` admits `-seed-scale` only together with
`-use-temp-store`. It creates one deterministic 2-hour meeting with 5,000
segments, four speakers, a versioned summary, no audio, and no model or user
preference access, then routes to the real Meeting Detail. The fixture skips
automatic chapter retitling so model work cannot contaminate a projection
baseline. An optional `-scale-auto-summary-update` writes summary revision 2
after three seconds through the normal scoped Store observation.

`MeetingDetailModel` starts the content-free `Meeting Detail First Content`
`OSSignposter` interval on the detail's first observation, not at model
creation, because SwiftUI may build and drop models it never shows; the loaded
view ends it once on its first appearance, and leaving before content appears
closes it as cancelled. The signpost contains no meeting identity, title, transcript,
speaker, path, or generated text. `scripts/run-detail-ui-baseline.sh` refuses
the notarized `/Applications/Portavoz.app`, launches only Portavoz Dev with the
disposable fixture, and records Logging plus SwiftUI/Time Profiler/Hangs. The
tracked Xcode 26.6 result reaches content in 522.30 ms and reports one 515.86 ms
initial hang. Time Profiler captures 15,908 samples with Meeting Detail and
transcript symbols. The SwiftUI template emits `Trace file had no SwiftUI data`
and zero update rows on this toolchain, so exact view-body invalidation remains
unmeasured rather than being represented as zero (D79).

Band 4B reruns the same installed Dev fixture after changing only the pure
`MeetingHealth` scan. `docs/evidence/detail-ui-baseline-20260716-after-health.json`
records first content at 91.87 ms instead of 522.30 ms and zero potential hangs
instead of one 515.86 ms hang. Time Profiler remains populated; the Xcode 26.6
SwiftUI lane retains the same explicit no-data limitation. The detail now
passes its 300 ms budget without view decomposition, a cache, or broader state,
so D80 leaves those structures unchanged.

The 25th XCUITest waits for the 5,000-segment title, transcript, chapter rail,
and delayed summary revision 2, then retains the
`meeting-detail-scale-5000-segments` app-window screenshot. This proves that
the scoped summary stream remains functional at scale; it does not substitute
for the unavailable SwiftUI update-cause lane.

The characterization baseline freezes the reviewed interaction surface. The
current generated `meeting-detail-interaction-contract.json` snapshots 528
state/control/presentation/keyboard/identifier/navigation signals across forty-one
reviewed detail files and assigns all 32 `MeetingDetailUITests` journeys to
exactly one of sixteen feature owners. Screenshot names derive from test bodies;
changing a control, route, owner, screenshot, or reviewed evidence digest
requires an explicit snapshot update.
Performance evidence is compared by value (parsed JSON), not by bytes; the
Node generator's formatting is canonical, and the pinned digest of the tracked
evidence changes only through a reviewed `snapshot`.

The scale fixture now accepts an explicit bounded segment count. Performance
automation additionally requires `-detail-performance-profile` together with
`-use-temp-store` and `-seed-scale`; playback uses a generated six-second
two-channel clip, while the 20k scroll profile has no audio. Production
launches cannot activate these journeys. The Aug 2026 Xcode 26.6 baseline
records 5k/20k first content at 111.25/197.35 ms, exactly five playback seeks
at p95 0.52 ms, exactly five transcript scrolls at p95 331.94 ms, and zero app
hitches or potential hangs. Time Profiler contains both detail and transcript
symbols. SwiftUI emitted no update rows for either profile, so exact body
invalidation counts remain explicitly unavailable (D222).

## UI verification — XCUITest first (Jul 12)

`make test-ui` (XcodeGen → `Portavoz.xcodeproj` → `xcodebuild test`)
defines 57 XCUITest cases in `Tests/PortavozUITests`: Automation (the
production `portavoz://record` route enters a visible disposable recording
whose `app.portavoz.mac.uitest-host` identity cannot shadow either installed
app),
Library (record button +
chips + time grouping + full Ask and command-palette answer/citation paths +
interrupted staging recovery + durable post-capture resume + typed recording-
start recovery + visible system-callback recovery + reader-owned live-caption
history and explicit Jump to live), Insights (heatmap + interlocutors), Onboarding (first listen +
advance), MeetingDetail (summary tabs reveal ▸, typed overview/decision/action-item and role-separated Apuntador source transcript/audio navigation, explicit correction/unsupported/clear review, explicit confirmed-person
memory, SRT/WebVTT export-menu availability, newest-recipe reload, right
rail health+chapters, post-meeting mirror, processing failure/retry, player skip+only-my-voice, compression, clip export, refine cancel, no-Apple-Intelligence summary setup routing and Apuntador requirements), and Settings (all categories,
independent transcript/summary language controls, proactive clean-install
Whisper preparation, explicit iCloud sync opt-in/existing-library separation,
custom structures, capture
controls, redacted support export, readable whole-library Markdown backup,
mirror, and live language switch via ⌘,). Every launch receives a
unique disposable `PORTAVOZ_AUDIO_ROOT` in addition to `-use-temp-store`, so
neither SQLite, audio, nor the encrypted participant-voice gallery can touch
the user's library or Keychain. `-seed-recovery`,
`-seed-processing`, `-seed-refine-running`, `-seed-just-recorded`,
`-seed-scale` with optional `-scale-auto-summary-update`,
`-simulate-recording-start-failure`, `-simulate-system-capture-stall`, and
`-simulate-live-transcript-browsing`, `-simulate-live-apuntador`, and
`-seed-without-summary` are
accepted only with the temp
store. `-simulate-no-apple-intelligence` makes the Foundation Models capability
deterministically `unavailable` with the system's Apple-Intelligence-off reason
without depending on the XCUITest host. The processing
fixture uses a deterministic fake local provider and no real audio, models,
biometric files, Keychain, or host Shortcut; it uses the normal exact request
factory and observes the original transcript and dependent summary after launch
resume. Seed-demo includes deterministic question and answer sources plus a
third segment at 200 s (mic channel) so there are two chapters and solo audio. Convention: all new
interactive controls carry `accessibilityIdentifier` (`area-cosa`) plus an
assertion in the corresponding `*UITests.swift`; computer-use is the last
resort. Feature-band evidence retains app-only screenshots at asserted
Library, the identified command-palette panel, Insights, Meeting Detail,
Apuntador evidence, confirmed-person memory, and post-meeting mirror checkpoints
so unrelated desktop content is never captured. `make test-ui-en` and
`make test-ui-es` use Xcode's explicit test language and region flags; the
complete 55-case suite remains the bilingual release gate. **Real bug caught
by XCUITest (not computer-use):**
`PlaybackRanges.complement` built an inverted `ClosedRange` (`200...6`) and
crashed when a voice segment started after audio duration; the fix clamps
before forming the range and has unit coverage.
**Real bug caught by local crash reports (D287, Aug 2026):** clear playback
emitted one attack ramp per local turn and one release ramp after it, but
`CleanPlaybackPolicy` merged only *overlapping* ranges. Two turns separated by
less than `attack + release` therefore produced overlapping ramps — observed as
a release of `[262.680, 262.800]` followed by an attack of `[262.700, 262.760]`
nested inside it — and `AVMutableAudioMixInputParameters` answered with an
Objective-C exception, aborting the app as soon as Meeting Detail prepared
playback. Nine of 39 real local meetings were unopenable, and Refine could
introduce the condition by rewriting turn timings. `volumeSchedule` now returns
the complete typed event timeline as pure policy and the composition only
replays it; ranges stay separate only when `canDuckBetween` proves the earlier
release ends no later than the later attack starts, using the same arithmetic
the schedule emits. `isStrictlyOrdered` revalidates at the AVFoundation
boundary and returns no mix rather than aborting.

**The same crash through the gap the check did not cover (D302, Aug 2026):**
that validation ran on `TimeInterval` seconds while the schedule is delivered as
`CMTime` at timescale 600. Two events ordered by microseconds are one instant
there, so a ramp proven non-empty in seconds could still reach AVFoundation
empty. The timescale now belongs to the policy: `CleanPlaybackPolicy.tick`
quantizes, `isStrictlyOrdered` compares ticks, and the composition builds
`CMTime` from that same tick. `audibleRanges` refuses a bound with no tick at
all — a non-finite or astronomically large time would make the ordering check
reject the whole schedule — and drops a turn shorter than one tick because such
a turn raises and lowers the microphone at the same instant, so its instructions
do nothing. (Keeping it would still pass the check; only the representable
guard is load-bearing.)

## Skill proposals in Meeting Detail (D316/D327/D328, Aug 2026)

The skill tier's first surface anchors proposals to their subject at zero
vertical cost. `SkillOfferMenu` (in `SkillOfferBanner.swift`) renders a badged
sparkles menu beside the document actions once the meeting has a summary,
offering four meeting-scoped skills: local recap draft, review-first email
recap draft, secret GitHub Gist publication, and text-only package export. The
placement is load-bearing:
Meeting Detail's column is
deliberately packed — a banner inside the height-ratcheted artifacts viewport
pushed the document's own controls out of the box (seven gates failed), and a
banner above it displaced the sections below (four more) — so proposals
occupy a slot that exists whether or not they do. Each row opens `SkillConfirmSheet`, which shows the exact
artifact — the composed recap verbatim, complete Gist Markdown/filename/host,
or the meeting title plus the destination already chosen in the native save
panel — and the declared capability chips. Confirming runs `ExecuteSkill`
(claim before effect, typed failure categories); the durable receipts render in
the `MeetingDetailActivityLine` popover beside the privacy receipt as
`skill-receipt-<skillID>` rows.

Offer policy is durable state, never session memory: dismissal writes
`skillOfferDismissal` (v34) keyed by the stable intent identity, a succeeded
recap retires its offer, an interrupted one-shot draft whose effect may have
started stays out rather than inviting a duplicate, export keeps offering per
destination, and a failed run keeps offering because retry is legitimate.
Recap delivery is the pasteboard — the same act as the manual sheet's Copy —
and the export writes
one atomic text-only `.portavoz` file. The local, email, and Gist one-shot execution
keys are read in one bounded exact-key batch; meeting receipts reuse that batch
plus one literal package-prefix read instead of one query per Skill.

The exact preview owns one proposal UUID and one proposal timestamp for its
complete presentation lifetime. A failed Confirm leaves the sheet on both, so
retry advances the same durable attempt without renewing the 15-minute
confirmation window or colliding with its idempotency key. If the
sheet is reconstructed after failure, the app looks up the exact key and
reattaches to its original proposal owner; it never transfers a claim between
UUIDs. The fail-once XCUITest adapter exists only with disposable storage and
hands the second attempt to the real pasteboard boundary. A recoverable reason
is rendered inside the still-open confirmation sheet beside the retry control,
not only on Meeting Detail behind the modal.

The preview remains load-bearing until handoff. Confirmation re-composes the
current durable recap and compares it with the approved subject/body before it
writes a claim; changed material returns a stale-proposal failure and requires
a fresh sheet. The accepted material is then captured for the effect, so no
second store read can change the clipboard artifact. `NSPasteboard.setString`
returning false settles the run as a typed recoverable failure. Once execution
starts, Cancel and interactive sheet dismissal are disabled; cancellation in
the smaller confirmed-before-begin gap records a visible terminal no-effect
receipt instead of stranding the run.

One SwiftUI constraint is load-bearing here: an empty ViewBuilder branch is
never installed, so the menu renders a hidden 1×1 anchor while empty —
otherwise the `onAppear` that triggers the offers load (through the
coordinator; the view file stays effect-free) could never fire, and the
menu could never learn it has offers to show.
XCUITest covers the whole journey in one launch
(`testSkillProposalJourneyFromBannerToReceipt`, EN+ES): offer menu → exact
preview → confirm → clipboard artifact → receipt → offer retirement →
durable dismissal. D321 adds a second bilingual journey that refuses the first
pasteboard handoff, retries the unchanged preview, and requires the successful
receipt plus byte-for-byte clipboard artifact.
The two real-app recap clipboard journeys use an independently allocated
UUID-named native pasteboard instead of the user's shared general board. The
composition accepts this destination only for a temporary store, the explicit
`-uitest-recap-pasteboard` flag, and a validated `app.portavoz.recap-test.<UUID>`
name. Production keeps the general board. The fail-once adapter and successful
retry share the same native writer; the app exits before the test releases its
board. This preserves the exact approved artifact and receipt assertions while
removing shared-host clipboard coupling; it does not claim general-board privacy
permission or delivery into an external application's editor.

The disposable Debug UI host also supports an explicitly requested, per-launch
owned exit for healthy final test disposal. The production and ordinary Debug
bundle identifiers reject it. The app watches its owner-private temporary
directory and accepts only a private regular request containing its exact launch
UUID and PID, then calls `NSApp.terminate(nil)`. An attached sheet or app-modal
window instead publishes refusal without choosing or dismissing anything. The
runner revalidates the captured native launch before official fallback and
retains process-exit and scratch-identity fences. Failed tests, interruption
cleanup and intentional abrupt-recovery steps retain official XCTest termination.
The runner's official/owned diagnostic modes reuse the same built products and
journeys; the storage proof checks actual exit outcomes and per-launch nonces.
No cleanup work is excluded from runtime measurement.
Healthy final cleanup uses bounded direct polling of the same public XCTest
`notRunning` predicate only when its captured native launch has already ended.
The original ten-second absolute deadline and bundle-wide native exit fence
must both pass before scratch removal; every other path retains the original
SDK wait. Actual live and ended launches characterize the public state getter,
while the original explicit SDK-state waits, nonce and recovery assertions stay
in place. This is deadline hardening, not a claim of aggregate runtime savings.

Recording UI fixtures preserve the requested target-stability duration and all
input guards while polling fresh geometry more frequently to account for native
attribute-read latency. Assist-tab selection is read from a fresh resolved
target snapshot; an unresolved target throws before later field input. The
negative selection proof performs no input. Text label/value alternatives come from
one fresh fallible target snapshot after the existing asynchronous presence check.
Missing targets remain false; resolution errors propagate, and already-present
localized labels or empty field values do not acquire a polling floor. Related read-only recording
assertions can share one coherent app observation, charging that read to the
original first deadline and retaining exact live fallbacks. A record action's
presence and actual localized label likewise share one target observation within
its original readiness deadline. More-popover readiness is proved by the actual
requested item's hittability, not an additional ignored container wait; the same
immediate proof can assert availability without another round trip. These test
observations never replace live target resolution for a click or keyboard input.

The Background Work indicator's direct Settings route also requires the exact
destination, native receiver and canonical search-editor handoff before outside
scrolling. Its route observations and handoff share the original ten-second
entry deadline, and failed or late readiness throws before the wheel helper.
The existing helper traverses only a known active editor and verifies its exact
value; an already inactive editor receives no key. This guards observed editor
state, not an unclassified interruption's identity or a general popover.
The recording/deferred-work journey similarly reasserts the native receiver,
proves the actual record target stably hittable, and rechecks native ownership
within its original fifteen-second entry deadline before clicking. It does not
claim to atomically exclude a later foreground change; the existing interruption
guard remains authoritative and does not dismiss another application's window.
Closing Settings in that journey targets its unique native close button, not an
application-wide shortcut whose key window may be the recording. Native admission,
target stability and the return to recording share the original ten-second
preparation deadline. A missing outage Stop throws before clicking.

## Review-first email recap handoff (D327, Aug 2026)

The first external Skill is deliberately a draft handoff, not an email sender.
`EmailRecapDraftSkill` lives in `ExternalSkills`, separate from the four local
definitions whose no-egress invariant remains executable. It declares
`readMeetingMaterial` plus `sendRemote`, is irreversible, and requires explicit
confirmation for every proposal. The meeting UUID is its only typed argument
and its stable idempotency key; recipients never enter the proposal because
Portavoz does not infer an audience.

Preview and execution reuse the existing summary-only `RecapComposer`. The app
captures one durable meeting/speaker/summary snapshot, renders the subject and
plain-text body, and tags the preview as email-specific so approval of a local
clipboard recap cannot authorize this boundary. Confirmation re-reads and
recomposes current material before the durable claim. Any subject/body or
surface mismatch fails stale with no handoff. The sheet displays the entire
subject and body, states that there are no recipients, and warns that the email
app may save or sync the text while Portavoz never sends it. The longer
capability labels adapt vertically when the localized row does not fit.

Only that sheet's **Open email draft** action supplies egress permission to
`ExecuteSkill`. Production creates `NSSharingService(.composeEmail)` inside
one main-actor operation, verifies that it can accept the body, explicitly
sets an empty recipient list and the approved subject, then performs the
handoff. No email SDK, network request, credential, AppleScript, recipient
lookup, or Send command exists. AppKit offers no synchronous proof that the
user saved or sent the draft, so success and its content-free receipt mean only
that the composer handoff was requested. An unavailable service settles as a
recoverable failure and keeps the original proposal retryable. A successful
handoff retires this meeting-scoped offer independently of local recap and
package export. An interrupted `executing` owner also keeps the offer absent:
the system composer may already have opened, so a duplicate cannot be proved
safe; its content-free receipt remains the recovery evidence instead.
That ambiguous receipt is labeled **handoff status unknown**, never **did not
open**.

Disposable XCUITest composition selects an inert opener that accepts non-empty
approved material but cannot launch the host email client. The bilingual
journey proves exact seeded-summary content, recipient and sync disclosures,
the localized submit boundary, foreground app ownership, receipt, and per-offer
retirement. An architecture test, not the journey, keeps pasteboard access out
of the email plan, delivery, openers, and composition. Physical default-client
presentation and handoff behavior on Tahoe remain field evidence.

## Review-first secret Gist publication (D328, Aug 2026)

`SecretGistPublishSkill` is a separate external definition with
`readMeetingMaterial`, `sendRemote`, and explicit per-proposal confirmation.
Its one typed argument and stable one-shot key are the meeting UUID. Meeting
Detail uses `PrepareMeetingDocument` to render the current canonical Markdown,
then previews the complete bytes, slugged filename, title description, and
fixed `api.github.com` host in a `SecretGistDraft`. The sheet explicitly says
that GitHub's secret Gist is unlisted rather than access-controlled: anyone
with the link can read it. Confirmation re-renders and compares the entire
draft before any claim, so changed meeting material requires a fresh review.
The potentially long exact body uses a selectable, read-only TextKit viewport
instead of a monolithic SwiftUI `Text`; the optimization does not truncate the
approved document.

The app prepares the existing Keychain-backed `AppGistDocumentPublisher`
before `ExecuteSkill`; a missing GitHub token is therefore a pre-egress
recoverable setup error. The exact proposal UUID becomes the
`DataEgressEventID` used by `URLSessionDataEgressGateway`. That event is
inserted before `URLSession`, so replaying the same stable proposal after an
ambiguous attempt hits the local primary key before a second request. GitHub
does not provide a create-Gist idempotency key, so every failure after publisher
preparation is intentionally shown as **outcome unknown**. Failed, interrupted,
or executing Gist receipts suppress re-offer and expose no retry action; the
user is directed to inspect GitHub first.

A successful 201 and local settlement shows the returned URL and leaves both
the content-free `publish-github-gist` privacy event and the ordinary Skill
receipt. If the URL arrived but settlement failed, it remains available only
in the confirmation sheet's terminal unknown-outcome surface; durable state
never stores the URL, token, or document. Disposable XCUITest composition
executes the same renderer, request codec, egress metadata validation,
proposal, effect, settlement, and store receipts but replaces network
transport with a stable
provider-shaped response. That proves app behavior, not physical GitHub,
browser, Keychain, or network behavior on Tahoe.

## Review-first GitHub issue creation (D434, Aug 2026)

One current pending action item with exactly one current evidence record exposes
**Create GitHub issue** beside its checkbox. The control is item-scoped rather
than part of the meeting document proposal menu because its subject is one
explicit action item. The first sheet stage accepts only one canonical ASCII
`owner/repository`: owners use alphanumeric characters and interior hyphens;
repository names additionally admit `-`, `_`, and `.`, while paths, queries,
fragments, percent encoding, empty components, `.` and `..` fail closed. The
second stage displays the exact repository, title, complete body, numbered
transcript citations, and the fact that these reviewed bytes will leave the
Mac. Stable `github-issue-*` identifiers cover every interactive control and
evidence/result state.

`PrepareGitHubIssueDraft` reads one coherent correction-aware Meeting Detail
projection, refuses stale summaries, completed or missing action items,
duplicate evidence records, and absent/stale/ambiguous transcript evidence,
then emits at most eight citations of at most 400 characters. Titles are
single-line and at most 240 characters; bodies are at most 20,000 characters.
Issue scaffolding follows the generated summary language rather than the app
locale, so shared meeting content remains English or Spanish consistently.
Confirmation rebuilds and compares the entire draft before it reads the
existing Keychain GitHub token or enters `ExecuteSkill`; changed material must
be reviewed again and cannot create a durable claim or egress event.

The proposal UUID is also the content-free `DataEgressEventID`, inserted before
the existing `GitHubIssuesExporter` starts transport. The stable execution key
contains meeting, action item, and canonical repository. Production uses an
ephemeral session with cookies and caches disabled, 15-second request and
20-second resource deadlines, and no waits-for-connectivity. The response is a
success only when its URL is HTTPS `github.com`, has no authority/query/fragment
ambiguity, names the exact reviewed owner/repository, and ends in one positive
issue number. Every failure after the remote attempt begins is shown as
**outcome unknown**, suppresses automatic retry, and directs the user to inspect
GitHub. The returned URL and issue material are transient; durable Skill and
privacy receipts remain content-free.

The disposable real-app path never reads Keychain or uses the network. It
passes the same draft, request codec, metadata validation, execution, receipt,
and response-fence boundaries with one stable provider-shaped URL. The combined
Gist-and-issue journey covers exact English and Spanish UI paths without a
second app launch. Physical GitHub authentication, provider state, slow or
interrupted networks, browser opening, and actual Tahoe behavior remain
field evidence.

## Suggested-actions control center in Settings (D317/D333/D335–D343/D359/D369–D379, Aug 2026)

Settings includes a dedicated **Suggested actions** / **Acciones sugeridas**
pane driven by
`LoadSkillControlCenter`, not preferences or view-owned policy. Its central
catalogue marks recap draft, review-first email recap, secret Gist publication,
review-first GitHub issue creation, text-only package export, resident pre-
meeting brief, and confirmed-commitment reminder draft as available. The pane
exposes an independent
global pause, per-available-skill enablement, and a segmented content-free
history view. A localized explanation states that Portavoz derives these
review-first actions from meeting evidence and that nothing runs before review
and confirmation. **Recent** contains every newest durable execution, **Waiting**
contains confirmed runs that have not begun, **Attention** contains executing,
failed, and any unknown future state, and **Completed** contains succeeded and
pre-handoff cancelled runs. It never executes a skill and does not invent egress
consent or standing rules; enabling an external row is not permission to hand
off content, because that authority exists only on the exact confirmation
sheet.

A separate **Suggestions to review** section reviews offers that the real Meeting Detail,
resident calendar, and Commitment Radar producers successfully reconciled into
schema v40. It is not reconstructed by scanning meeting, transcript, commitment,
or calendar content. Each row receives only an unrelated review UUID, current
Skill identity/version, one typed reason, the exact declared input-data classes,
and first/last observed times. It explains why the offer appeared and lists the
categories it may use without receiving the stable offer key, opaque subject,
title, transcript, preview, arguments, destination, or recipient. The privacy
copy keeps the exact preview and confirmation on the original surface.
**Review in context** sends only that unrelated review UUID; a transient typed
resolution can route meeting rows to Meeting Detail and commitment rows to the
focused Commitment Radar, while the bounded list itself remains subject-free.
Calendar rows show **Review in menu bar** because SwiftUI has no public action
for programmatically opening `MenuBarExtra`. **Dismiss** independently sends the
same unrelated UUID and never receives the stable offer identity.

Every built-in `SkillDefinition` declares a nonempty input-data ceiling in
addition to effect capabilities, and every exact `SkillProposal` requests a
nonempty subset before admission. Reconciliation is bounded to 200 candidate
intents, central review to 100 storage rows and 50 application rows. The review
prunes expired calendar offers, revalidates every record against the current
catalogue version/reason/data contract, and honors both the global pause and
individual disablements. Subject deletion cascades meeting and commitment rows;
calendar rows expire at the original event start because EventKit identity stays
opaque. Dismissal and one-shot execution admission retire the exact offer
authority atomically. Package export remains intentionally reusable: its offer
is destination-free, while every approved destination owns a separate exact
execution claim.

Central dismissal resolves a still-live review UUID, writes the existing
stable-intent tombstone, and deletes its authority row in one storage
transaction. An expired, concurrently retired, or repeated UUID returns one
content-free unavailable result and the app reloads authoritative rows. A
storage failure retains the original row, shows an inline retry, and leaves
verified pause/enablement usable. No optimistic removal is accepted. A stale
producer reconciliation skips already-dismissed active keys in the same write,
so it cannot recreate the row after reading subject state earlier.

A verified empty or populated proposal projection exposes **Refresh suggested
actions**. The action performs only the existing bounded content-free review
read, so offers created, retired, paused, or disabled from another product
surface can be reconciled without closing Settings. During that read, the last
verified rows remain visible only as disabled evidence and an identified
refreshing state replaces the action. Failure removes those rows and returns
to the existing unavailable **Try again** path. Initial loading and
unavailability have no competing refresh; receipt loading remains independent,
while control and proposal mutations fence the action. There is no timer,
polling, observer, new store, proposal mutation, or execution authority.

Every row and review, dismissal, retry, or resident action also receives a
localized **Proposal n of total** accessibility suffix derived only from the
current bounded verified order. The random review UUID remains SwiftUI identity
and the existing 50-row application ceiling bounds enumeration. Two meetings
that propose the same Skill therefore have distinct English and Spanish Voice
Control/VoiceOver names without revealing either subject. The ordinal is not
durable and may change when the verified list changes; no stable offer key,
subject UUID, title, transcript, preview, argument, destination, or recipient
enters the label. The enumerated rows use a bounded compatibility array instead of a direct
`EnumeratedSequence` collection.

An already-open exact confirmation is also fenced. `ExecuteSkillRequest`
carries the reviewed offer key separately from the effect's idempotency key;
storage accepts equality for one-shot work or the exact `offerKey:` prefix for
destination-scoped package exports. The durable claim resolves an exact owner
first and checks the dismissal before granting a new one. Thus whichever SQLite
write commits first owns the outcome: a prior dismissal refuses the stale
execution, while a prior claim remains idempotently resolvable because it has
already durably accepted the user's subject-surface approval.
Opaque provider identity bytes are preserved. Settings still cannot confirm,
execute, or create standing rules.

The inert return path revalidates the current catalogue version, typed reason,
global pause, individual enablement, expiry, dismissal, and exact subject shape
before routing. Missing or concurrently retired authority returns one
unavailable result and reloads the list; a thrown read retains the row and
shows an inline retry. The primary `WindowGroup` carries the constant Codable
value `MainWindowIdentity.primary`, so `openWindow(id:value:)` fronts the one
existing library window rather than creating a duplicate. `pendingRoute`
still handles both warm and cold main scenes, and Settings dismisses itself
after the destination is admitted. No proposal is constructed or executed.

Closing a receipt inspector without choosing a recovery route returns keyboard
and assistive focus to the exact receipt row that opened it. Settings retains
only that proposal UUID until native sheet dismissal finishes, then sends one
focus request to `SkillActivitySection`; the row owner applies local SwiftUI
keyboard and accessibility focus after its reconstructed focus scope is ready.
Choosing recovery clears the request because Settings is about to close. The
native Escape dismissal remains the modal cancel contract, and no receipt
payload or execution authority is added to the focus path.

Loading, unavailable, empty, and populated activity are mutually exclusive
presentation states. Loading takes precedence even when a previous snapshot
matches the selected scope, so changing scope and refreshing after a verified
receipt mutation both remove old rows before awaiting storage. Each verified
empty title names Recent, Waiting, Attention, or Completed and describes what
would appear there; it never implies that history was deleted.

The control-center use case begins policy and bounded receipt reads together but
preserves their separate authority. A missing or corrupt policy still fails the
whole pane closed. A receipt-only read failure returns the verified policy and
catalogue with no receipt rows plus an explicit unavailable marker. Settings
therefore keeps policy and proposal actions usable, exposes only the activity
retry, and never labels an empty array as verified history. A policy mutation may
start while a receipt read is pending: it invalidates the older load identity,
owns its write and fresh snapshot, and prevents the late read from overwriting
the mutation result.

Empty and unavailable transitions expose combined localized status semantics
and request one medium-priority VoiceOver announcement through the public
AppKit application notification. Loading remains silent to avoid repetitive
speech, and Retry stays a separate keyboard-reachable button. The app retains
no observer, timer, window, or accessibility object for this handoff.

The switches write SQLite v35 state. Global pause leaves every individual
choice intact; resuming restores those choices. Meeting proposals read the
same state and disappear while paused or disabled. A confirmation sheet that
was already open still has no stale authority: `ExecuteSkill` re-reads policy
immediately before admission and before any durable claim or effect. Missing
or corrupt singleton state fails closed. A Settings read failure shows an
explicit unavailable/retry state and never renders an implicit enabled
control.

If a control mutation or its owned verification read fails, Settings retains
the last verified snapshot, disables all policy switches, and exposes one
**Reload controls** action in the same pane. That action calls only the
generation-fenced control-center read; it never repeats the ambiguous mutation,
because the write may have committed before its response failed. A successful
read replaces pause, per-Skill, receipt-scope, and receipt state with durable
truth and re-enables the switches without reconstructing Settings. Another read
failure keeps the stale snapshot disabled and the reload action available.

Each available row also renders two independent truths. Its transfer boundary
is derived from the definition's declared capabilities: `sendRemote` means the
material may leave Portavoz, while every other contract says only that Portavoz
performs no direct network handoff. The latter deliberately does not claim that
a chosen file destination, clipboard consumer, Reminders list, or other native
app cannot sync. The second label derives from `confirmationPolicy`; all current
Skills therefore disclose that approval is required for every run even while
their enable switch is on. Titles and skill identifiers never select either
privacy statement.

Every activity scope is bounded before presentation (20 by default and 50
maximum). ApplicationKit requests exactly one additional continuation sentinel,
so the actual storage limits are 21 or 51 and remain below StorageKit's hard
100-row boundary. The sentinel never enters the returned visible receipts.
Results are ordered by `(updatedAt DESC, proposalID ASC)`. The user may choose
one exact available catalogue Skill or **All actions**, plus **Any time**, the
past 24 hours, past seven days, or past 30 days. ApplicationKit resolves the
rolling period from a fresh reference date for every explicit read, while
StorageKit receives only an optional inclusive absolute `updatedAt` lower bound.
The optional identity and time predicate are composed with the lifecycle
predicate before `LIMIT`; the view never filters an already-loaded page and
therefore cannot fabricate an empty result for older matching receipts. A
non-catalogue identity or non-finite reference fails before either
control-center store read, while malformed storage identities or cutoffs return
no rows.

Recent uses its full v35 index; schema v39 adds one partial direction-matched
index for each state scope. Schema v42 adds one full and three state-partial
`(skillID, updatedAt DESC, proposalID ASC)` indexes for exact-Skill reads. The
period predicates reuse the same filtered or unfiltered indexes and add no
schema. The query explicitly pins the matching index so an empty or sparse
scope cannot fall back to a state-leading index plus a temporary sort.
The Attention predicate excludes only known waiting and terminal states, so a
future state remains visible for review. Malformed durable proposal identities
fail the projection instead of silently disappearing from the audit surface.

Each selected scope begins with the 20-row application window. **Show more
runs** appears only when the verified 21st row proves that more matching history
exists. Exactly 20 matches therefore render all 20 without a false expansion
action or redundant 50-row read. Activation performs one explicit replacement
read at the existing 50-row ceiling. The control disappears after expansion,
even when a 51st sentinel proves that the product ceiling hides older history;
there is no infinite scroll, cursor accumulation, count query, or background
prefetch.
Changing scopes, the exact Skill filter, or the update period resets to 20
before the next read, while same-selection refreshes and verified policy
mutations retain the selected 20-or-50 limit and compute the rolling boundary
again. A returned snapshot is adopted only while its scope, Skill identity,
period, limit, and generation still match. The accessible menu values name the
current localized Skill and period. A verified period-filtered empty state says
the time period matched no run and also names the exact Skill when selected.
If that verified empty result still has an exact Skill or update-period filter,
**Clear activity filters** removes both in one action without changing Recent,
Waiting, Attention, or Completed. The ordinary selection task resets the
history window to 20 and reloads; the action disappears for an unfiltered empty
state, receipt rows, loading, and unavailable history. The empty explanation
and the identified button remain separate accessibility elements so the
control is not flattened into static copy.

A verified empty or populated scope also exposes **Refresh activity**. It
performs only the existing control-center read with the selected scope, exact
Skill filter, update period, and current 20-or-50 limit, so an execution that
changed outside Settings can be re-read without changing selection or
reconstructing the window. Refresh uses the normal loading state, hides stale
rows immediately, and keeps the same scope/Skill/period/limit/generation
adoption fence. It is absent
during loading and unavailability, where the existing retry remains
authoritative. No timer, polling, observer, receipt mutation, or execution
action is introduced.

The request and returned snapshot carry the selected scope, optional Skill
identity, and update period. Settings does not show an older snapshot under a
new selection while its read is in flight or after it fails. A receipt-only
failure presents an explicit retry and no receipt rows, while keeping the
independently verified pause and per-Skill controls usable. A failed control
mutation still disables those controls until their durable policy can be
verified again.

Each receipt row is an accessible button that opens the first AUTO-6 inspection
slice. StorageKit reads the current projection and its oldest-first append-only
events in one snapshot and verifies their predecessor links and projected tail.
`LoadSkillReceiptInspection` then replays the permitted confirmation, begin,
retry, success, failure, and pre-handoff cancellation transitions. Missing,
incomplete, impossible, or unknown evidence produces one explicit unavailable
state; it never fabricates a timeline. Storage probes at most 257 rows and
refuses to materialize more than 256 events for one receipt. The sheet shows
only the adapter-aware current status, causal event label, attempt number,
typed failure category, and timestamp. It does not
receive or render the idempotency key, arguments, destination, result, meeting
title, transcript, or summary. The inspection-error **Try again** repeats only
that read and cannot execute or retry a Skill.

Inspection does not make every receipt depend on execution policy. It reads
and causally replays the audit first. A non-failed receipt derives historical
source context without a policy read, and external/destructive failure guidance
derives its verification-only boundary the same way. Missing, legacy, or stale
subjects resolve unavailable before policy as well. Only a failed local receipt
with an otherwise-valid current subject/catalogue match reads global pause and
per-Skill enablement. Cancellation is checked around those boundaries, so an
unrelated policy failure cannot erase verified history or outside-outcome
guidance, while local recovery still fails closed.

A verified Waiting receipt has one additional action: **Revoke approval**.
The sheet sends only the proposal UUID to `RevokeWaitingSkillExecution`, which
can request only the existing pre-handoff cancellation transition. The action
is absent for executing, failed, succeeded, cancelled, missing, or unverified
receipts. SQLite serializes revocation with begin: revocation first records one
cancel event and prevents execution; begin first returns unavailable because
the effect may already have started. A thrown write keeps the waiting receipt
and an inline retry. A verified revoked or unavailable outcome reloads the
inspection and currently selected activity scope from storage. The sheet never
receives the offer or idempotency key, arguments, subject identity,
destination, result, or meeting content and therefore cannot execute or retry
an effect.

A verified failed receipt now derives one recovery classification from its
causal audit, projected typed failure category, exact v41 subject, current
catalogue version, and current global/per-Skill policy. A local recoverable
meeting or commitment run exposes **Review recovery in context**. That action
sends only the proposal UUID, re-reads the same authorities, and returns at most
an inert route to Meeting Detail or focused Commitment Radar. The destination
must rebuild a fresh proposal and exact preview before any new confirmation;
the receipt action itself cannot begin, settle, or perform the failed effect.
The sheet records that route and dismisses first. Its parent `onDismiss` then
opens the value-scoped primary scene and closes the weakly captured exact
presenting Settings `NSWindow` through one narrow AppKit boundary. A SwiftUI
`DismissAction` captured by the sheet or presenter does not own that window,
`dismissWindow` leaves the Settings host open after this modal transition, and
the process key window has already returned to the primary scene at that point.
The bridge keeps only a weak reference and invokes `close()` on that exact host.

Calendar recovery remains explicit guidance to use the resident menu-bar
surface. External or destructive failures expose only a warning to verify the
outside destination because the outcome may already exist. Missing/deleted
subjects, legacy pre-v41 receipts, disabled policy, stale catalogue versions,
and malformed histories provide no recovery action. A thrown route resolution
keeps the receipt and shows a retry for that read only. Settings still receives
no subject, arguments, offer key, idempotency key, preview, destination,
recipient, confirmation, or effect authority.

Every verified non-failed receipt separately classifies whether its current
source can be reviewed. Meeting and commitment receipts expose **Review source
in context** after the causal audit, exact catalogue version, subject kind, and
current foreign-key-backed subject all validate. Historical review deliberately
ignores global pause and per-Skill disablement: those policies gate proposals
and execution, not access to existing evidence. Calendar receipts instead
explain that their original event remains resident in the menu bar because
public SwiftUI cannot open `MenuBarExtra` programmatically. Failed receipts do
not receive this general route and retain the stricter recovery behavior above.

The source action sends only the proposal UUID and can return only the existing
inert meeting or commitment route. It neither changes the receipt nor runs the
Skill. Missing/deleted/legacy subjects, stale catalogue versions, mismatched
subject kinds, malformed causal history, and calendar subjects without a direct
opener return unavailable. A thrown resolution retains the receipt timeline,
the route retry, and the independent Waiting revocation action. Both source and
recovery navigation use the generic weak Settings-window bridge after the sheet
dismisses; neither route carries content or effect authority into Settings.
The reference follows the exact attached view's window, including detachment.
A view-controller bridge separately positions disposable Settings after native
presentation, so initial placement and saved-frame restoration cannot overwrite
the test policy. Ordinary Settings retains the user's saved position and level.

### Standing-rule control plane (D435)

ApplicationKit now owns a separate, bounded standing-rule authority boundary;
it does not reinterpret the Suggested-actions toggle or one-shot confirmation.
The closed catalogue contains one template: automatically prepare the existing
local pre-meeting brief for each upcoming calendar event. Creation requires the
exact current `PreMeetingBriefSkill` version, reversible capabilities, no
external effect, and no file writing. The default daily ceiling is three and
the persisted contract admits at most eight per rule.

`CreateStandingSkillRule` is idempotent on the closed
trigger/predicate/action tuple. `LoadStandingSkillRules` concurrently reads the
bounded rule set and existing Skill policy, then marks a rule effectively
enabled only when its template/version is current, its own switch is on, and
neither global pause nor per-Skill disablement blocks it. A stale rule can be
disabled or deleted but cannot be re-enabled. Control mutations contain no
event title, attendee, transcript, meeting identity, provider, destination,
prompt, credential, or result, and they create no execution receipt.

This D435 slice alone included no SwiftUI surface or execution scheduler. Its
authority was therefore inert until the separate execution owner below.

### Standing brief execution (D436)

Schema v47 and `ExecuteStandingPreMeetingBrief` bind one effectively enabled
rule to one exact upcoming event occurrence. Admission is limited to the final
two hours before start and rechecks the rule snapshot, global pause,
per-Skill disablement, one-shot dismissal, manual ownership of the event,
single flight, and the local-day daily budget in the claim transaction. The
existing local `PrepareMeetingBrief` workflow runs under a 30-second deadline;
the complete event is re-resolved and must remain unchanged before the bounded
brief artifact and successful receipt publish atomically. Confirmed or
recoverable-failed work may resume for at most three automatic attempts.
Persisted `executing` work is outcome-unknown and never repeated.

`StandingPreMeetingBriefSupervisor` is the single process owner. It starts only
after normal app readiness, recovers bounded pending owners before considering
new events, consumes EventKit change notifications only as invalidation
signals, and retains at most one wake for the next lead-window boundary.
That wake also considers the next local midnight so the bounded
today-plus-tomorrow EventKit horizon refreshes even without a calendar edit.
Signals coalesce behind one actor worker; there is no polling or retry timer.
Recording cancels background preparation while preserving its exact confirmed
owner, and the inactive transition resumes reconciliation. The synchronous
recording bridge may enqueue active and inactive actor calls independently, so
the suspend boundary rechecks the shared current capture state when it executes:
a stale suspend observed after capture ended is converted into an idempotent
kick and cannot strand the pending owner. Global pause and an
empty enabled-rule set cancel any stale boundary wake. Temporary-store launches
install an empty event source and never read the user's host calendar.
Unexpected store or event-resolution failure is different from an exact event
that legitimately moved. The latter retires or skips only that occurrence; the
former restores the complete or proposal-scoped request, finishes explicit
waiters with the error, and waits for the next real invalidation instead of
spinning. A generation fence rejects retired workers before they restore
pending requests or settle current waiters. Observation ownership is reserved
before awaiting the calendar subscription; subscription completes before the
initial reconciliation so intervening calendar signals remain buffered.
Concurrent starts therefore share one observer, and a subscription returning
after Stop cannot install a replacement owner. Cancelled policy/calendar reads
cannot change the boundary wake, including a newer worker's wake; calendar
completion also rechecks capture admission before scheduling. Observer and
timer signals check cancellation inside the receiving actor, not merely before
the actor hop. Stop remains nonblocking when a platform dependency has not yet
returned; direct explicit reconciliation keeps its separate caller authority.
Every explicit reconciliation or selected-retry caller has a UUID-scoped
throwing continuation. Caller cancellation removes and resumes only that waiter,
including the cancellation-before-registration race; the process-owned worker
continues and can satisfy other callers or settle its durable execution.

### Standing action control and recovery (D437)

`StandingSkillAutomationCenterSnapshot` combines the verified D435 controls
with a standing-authority-only receipt projection. It returns 20 visible rows
by default, probes one successor, and expands once to 50; general Skill
receipts are never filtered in memory to manufacture this history. A brief
artifact loads separately by proposal UUID and must pass Storage digest/bounds
plus the Application codec before presentation.

Suggested actions Settings now contains one bilingual **Automatic local
actions** section. It owns a deterministic preview and 1...8 daily-limit
Stepper, create, inherited global pause, enable/disable, inline delete
confirmation, state/history, explicit recoverable-failure retry, and a private
brief review sheet. Ambiguous writes retain the last verified view and offer
only a read reload. Create, enable, and delete call the existing serialized
supervisor's `reconcileNow`; retry calls its proposal-scoped `retryNow` so the
selected failed receipt is the only owner resumed and no new calendar work is
discovered. The view and `AppServices` do not own a second executor. Deleting
the rule restores the preview but retains immutable history and artifacts.
Create, enable, delete, and explicit retry propagate an unexpected supervisor
failure into the existing fail-closed mutation state before read-back; Settings
retains its last verified snapshot and offers only a read reload.
Cancelling one presentation request releases its waiter promptly without
cancelling the shared reconciliation or converting another caller's result.
The presentation boundary checks `Task.isCancelled` rather than treating every
thrown `CancellationError` as caller cancellation. A cancellation-shaped
dependency failure therefore shows the mutation error and disables create,
enable, delete, and retry until a verified reload replaces the stale snapshot.
Read-only artifact inspection remains available.

Temporary-store XCUITest composition uses the production store and supervisor
with a public/synthetic bilingual brief, an empty host-calendar adapter, a
no-model preparer, and one explicit fail-once launch argument. The complete
create → failure → retry → artifact → pause → disable → delete journey therefore
tests real app state without Calendar permission, model assets, or private user
meetings. Clipboard, export, reminders, email, Gist, GitHub, network, and
destructive effects remain explicit-per-proposal only.

D379 historically froze the 0.8.0 public catalogue at six actions. The current
implemented catalogue contains seven fixed definitions after D434; public copy
continues to use action vocabulary while internal `Skill` types, IDs,
migrations, telemetry, and accessibility identifiers stay stable. The only
standing action admitted for 1.0 is D435/D436's closed, reversible, local
pre-meeting brief template; user-authored actions and additional standing
workflow kinds remain out of scope.

Twenty bilingual XCUITest journeys cover the pane: plain-language review-first
comprehension; fail-closed control
loading; read-only recovery after an unverified control mutation; isolated
scope failure; stale-row-free activity transitions; explicit bounded history
expansion from 20 to 50; explicit same-scope refresh that preserves the expanded
window; isolated proposal failure;
successful and failed Proposed review routing; successful and failed Proposed
dismissal; successful and failed Waiting revocation; successful and failed
failed-run recovery routing; successful and failed non-failed receipt source
routing; exact keyboard/accessibility focus restoration; and the main
disposable journey. The mutation-recovery case proves the failed toggle never
looks committed before verification, controls stay disabled until a verified
read adopts the already committed durable value, and reload neither repeats the
write nor closes Settings. The source success returns a real Waiting fixture to
its exact Meeting Detail without a confirmation sheet or duplicate main window.
The history case seeds 25 content-free destination-scoped approvals, proves
exactly 20 rows appear initially, then reveals all 25 through one explicit
expansion whose control does not become unbounded pagination.
The refresh case selects that 25-row Waiting projection, expands it, triggers
the delayed production read through the identified refresh action, observes the
ordinary stale-row-free loading state, and verifies the 50-row window remains
selected when all 25 rows return.
The source failure preserves its causal event, receipt row, independent revoke
action, Settings window, and route-only retry. The main journey disables export,
pauses all Skills, proves offers stay absent, resumes without losing the
individual choice, confirms the remaining recap proposal, traverses all four
activity scopes, checks typed why/input explanations from real producers, opens
its causal receipt, and verifies both content-free boundaries.

## Resident pre-meeting brief proposal (D322, Aug 2026)

The existing next-meeting card now proposes the available pre-meeting brief
Skill when Calendar access already exists. The resident surface never prompts.
EventKit supplies one opaque `eventIdentifier`; Portavoz does not derive an
identity from private title, attendee, or timestamp content. Identifiers may
disappear after a full calendar sync or change when an event moves calendars,
so exact lookup failure retires the open confirmation as stale instead of
guessing another event.

Selecting **Prepare brief** composes the same cited `MeetingBrief` used by the
manual Library flow and shows that exact immutable artifact, its evidence, and
the two local capabilities before confirmation. The model allocates one
proposal UUID with that preview. Confirmation re-resolves the exact opaque
event and compares the complete event snapshot before `ExecuteSkill` claims the
attempt. The effect then crosses one process-owned local-draft boundary with
the approved artifact verbatim; it does not read Calendar, Ask, storage, or a
model after confirmation. Success retires the event-scoped offer, presents the
same artifact, and appears in the global Skills receipt history. Failure keeps
the original proposal retryable. A rebuilt presentation may resume only that
failed owner; a different owner that settled or may have delivered makes the
new preview stale. Dismissal is durable for that event, while
pause and per-Skill disablement remain independent global controls.

The confirmation, result, event actions, dismissal, errors, and capability
chips have stable accessibility identifiers. The bilingual XCUITest journey
mounts the exact production `MenuBarContent` and model in a disposable app
window because `MenuBarExtra` belongs to SystemUIServer and cannot be opened
deterministically across supported macOS versions. It proves exact preview,
confirmation, unchanged result, offer retirement, and the global durable
receipt without reading the host Calendar. Opening the actual status item on
Tahoe remains a field-shell check, not something this host claims.

## Confirmed commitment to Reminders proposal (D323, Aug 2026)

Commitment Radar now projects the Reminder Draft Skill only for confirmed,
non-deleted commitments on the current bounded page. `LoadReminderDraftSurface`
combines one policy read, one bounded dismissal read, and one batch execution
read for at most 200 exact idempotency keys. A succeeded receipt remains on the
commitment even while Skills are paused or disabled; only an actionable offer
disappears. A failed durable owner is the only retryable state, and retry keeps
that owner's proposal identity.

Selecting **Create in Reminders** opens the exact projected title and due date,
then inspects authorization without prompting. Portavoz requests Reminders
full access only after the explicit **Allow Reminders Access** action. When
authorized, it binds the preview to the default list's bounded opaque EventKit
identifier and visible title; no fallback list is selected. Immediately before
execution, the app re-reads the exact commitment and Skill policy, verifies the
durable owner, and re-resolves the approved list. The EventKit boundary checks
authorization and list identity again, constructs the reminder and saves it
through the same process-owned `EKEventStore`. A removed or renamed list,
permission change, stale commitment, or competing durable owner fails closed.
The sheet keeps an explicit **Refresh list** recovery action so a rename,
removal, or new system default can be re-resolved and shown before another
confirmation instead of trapping the user in a retry loop against stale data.
An external save error is deliberately reported as unverified rather than as a
known non-creation: the user is told to check Reminders before retrying because
an external store can fail after the handoff boundary becomes ambiguous.

Success retires the subject offer and leaves one content-free receipt both in
Radar and Skills Settings. Dismissal is durable only for that commitment. The
disposable XCUITest platform starts undetermined, grants access only through
the production permission action, exposes one exact fake list, and never reads
or writes host Reminders or TCC. The bilingual real-app journey covers preview,
explicit access, exact destination, confirmation, offer retirement, and both
receipt surfaces. Physical Tahoe TCC prompt, default-list, and save
behavior remain field evidence.

### Persistent capture warnings (D482)

The recording surface and compact HUD expose microphone failure separately
from remote callback liveness. Stop does not automatically terminate the healthy
peer before the user decides. Meeting Detail displays a durable per-channel
capture warning above derived artifacts; processing success cannot dismiss it.
Copy explicitly distinguishes reviewing available audio from recovering missing
audio. The disposable real-session fixture drives a finite public PCM prefix
through native CAF publication, Stop, SQLite, and app relaunch without hardware
permissions, installed models, or private meetings.

Zero-file failure preserves a `capture.no-audio` record and does not claim that
an audio recovery file exists. Failure callbacks carry the recording generation,
so delayed notifications cannot contaminate a later recording's health state.

## Inference preparation evidence

Resource collection also requires `summary-runtime-preparation-v1`. Immediately
before the three Summary samples, one additional disposable process executes
the identical public Summary workflow and must complete with persistence. It
writes its cold first-use resource observation into a separate preparation
folder and only then publishes its fixed mode-0600 marker. That observation is
retained but is not one of the three independently measured steady samples.
Missing, duplicate, relative, failed, unchanged, or non-persisted preparation
cannot qualify. All ordinary Summary launches omit the marker option and retain
their existing behavior. The two inference-preparation prerequisites do not
relax measured workloads, sample counts, timing budgets, or cold-start claims.

### Deterministic Notes evidence inspection

The disposable Notes answer fixture participates in the existing finite Ask
ready/continue handshake instead of sleeping for 700 milliseconds. The real-app
journey waits for Notes generation readiness, verifies the pending citation's
localized author and exact timestamp while completion is held, explicitly
releases generation, then verifies the final answer and persisted citation.
This changes only temporary-store fixture composition, not production latency.
The handshake uses the launch-owned temporary directory and retains cancellation,
cleanup and the original deadlines. No assertion or runtime budget is removed.

### Explicit model-memory profile (D526)

Intelligence Settings offers an identified Lightweight model memory toggle
immediately after model selection, before language and assist settings.
Balanced remains the default for both new and existing installations; missing or
invalid values resolve without rewriting model choices. A change persists
`modelMemoryProfile` and reschedules the recording (Parakeet/diarization), quality
(Whisper), and language (built-in MLX) groups. Lightweight shortens idle retention
to 60 seconds for speech and 30 seconds for Whisper/MLX; it never removes
active-use protection. It neither deletes downloads nor switches engines,
summary providers, compact/Turbo selection, or governor admission tiers. Semantic
embedding, external providers, and OS-managed models keep their own lifecycles.

Balanced keeps speech for ten minutes and Whisper/MLX for two minutes. There is
one cancellable pending deadline per group; replacement cancels the old task,
including before it registers a clock wait. Active preparation retains its
readiness status when release is refused. The next use after release may pay
model-loading latency, so the UI does not promise a RAM ceiling or universal
speed improvement.

`AppModelMemoryCapacity` converts physical bytes to whole binary GiB for provider
discovery and compares exact bytes for the at-most-8-GiB lightweight suggestion.
Zero means unknown. Recommended memory guidance is displayed for Whisper variants;
below-guidance Macs receive advice, not an admission ban. Both variant choices
remain available. Compact is still a disk-saving option: there is no measured
RAM advantage that would justify silently choosing it for an existing or new
installation. A profile choice never starts a model download.

The import supervisor retains its drain task through the asynchronous idle-wake
lookup, even after model processing ends. Admission during that read queues one
replacement owner; suspension cancels and joins the read before returning. A late
lookup error from a retired generation cannot restore an obsolete queue warning.
The suspension method is an internal lifecycle seam, not a user-facing pause-all control.

### Storage-move admission

Recording start and Settings root migration share the MainActor-owned storage-move
admission fence. The mover sets it before its first suspension and retains it
through commit or rollback; recording start checks it before publishing
`preparing`, with no suspension between those steps. If capture wins admission
first, the existing migration activity gate rejects its preparing/recording/
processing phase. This is a process-local fence, not an interprocess file lock.

### Command-line tool in Settings (D582)

`PortavozLauncher` is the app's `@main`: when `CommandLine.arguments[0]` ends in
`portavoz-cli` it runs `PortavozCLI.main()` on the main actor and exits,
otherwise it calls `PortavozApp.main()`. Settings › Automations adds
`CommandLineToolSection`. With the tool present it shows the
link status (`settings-cli-status`), Install… or Replace link… behind a
confirmation (`settings-cli-install`, `-install-confirm`), Remove when the link
is this app's (`settings-cli-remove`), the PATH line to copy once installed
(`settings-cli-copy-path`), and copyable Claude Code and MCP JSON commands
(`settings-cli-copy-claude`, `-copy-json`); each Copy goes through `PasteboardCopy`,
and the copies name the link once installed and the tool inside the app otherwise; failures show `settings-cli-error`. A build
without the tool says so (`settings-cli-unavailable`). `CommandLineToolLink`
(PlatformKit) only creates, replaces or removes a symbolic link at
`~/.local/bin/portavoz-cli`; a file there is reported as blocked and left
alone. Disposable launches use a scratch directory, and `-seed-command-line-tool`
adds a stand-in tool so the install journey runs without touching the home
directory.

The same section exposes the opt-in toggle **Allow MCP clients to read active
recording** (`settings-mcp-live-window-toggle`, off by default), persisted in
SQLite (`mcpLiveWindowPolicy`) via `MCPLiveWindowModel` so `portavoz-app` and
`portavoz-cli mcp` always agree and disposable launches stay isolated. While
enabled during capture, `RecordingController` mirrors a bounded tail of
confirmed captions into `liveRecordingCaption` on a coalesced background
cadence; turning it off atomically erases every live caption row.

### Live call timeline copy

`RecordingMoreMenu` (`RecordingToolbar.swift`) exposes **Copy timeline so far**
(`recording-copy-timeline-so-far`), and `RecordingHUDView` exposes a compact
copy button (`recording-hud-copy-timeline`). Both format the active session's
confirmed turns and anchored markers/notes via `PortavozCore.LiveTimelineFormatter`
with real wall-clock `HH:mm` timestamps, copy via `PasteboardCopy` without
interrupting capture or live transcription cadence, and show a brief confirmation
only after the pasteboard write succeeds.

### Markdown table rendering

`PortavozCore.MarkdownDocument` parses block-level Markdown including GitHub-flavored pipe tables (left/center/right alignment markers, escaped `\|` cells, uneven rows, optional outer pipes, and `<br>` normalization outside code spans). `MarkdownText`, `MarkdownTableView` (`markdown-table`), and `MarkdownInlineRenderer` render tables with header fills, 1 pt dividers, zebra body rows, wrapped cell typography, `[n]` citation substitution inside formatted runs without breaking surrounding emphasis, and bounded horizontal scrolling on narrow panes in Light and Dark appearances. They power meeting summaries (including evidence-backed sections via `MeetingGeneratedEvidenceBody`), Ask responses (completed and streaming), and the Command Palette.

### Merge meetings (`MeetingMergeBanner` & `MeetingMergeSheet`)

When `MeetingMergeCandidatePolicy` finds an undismissed same-event peer within
30 minutes (matching local `meeting.calendarEventID` or `MeetingBriefLines.titleKey`,
which keeps the time of default titles so unrelated recordings never match),
`MeetingDetailView` renders `MeetingMergeBanner` (`detail-merge-banner`,
`detail-merge-banner-confirm`, `detail-merge-banner-dismiss`) with a bordered
surface and no leading accent bar. The `…` More menu in `MeetingDetailActionSection`
also offers **Merge with another meeting…** (`detail-action-merge`), opening
`MeetingMergeSheet` (`merge-meeting-sheet`, `merge-meeting-peer-<uuid>`,
`merge-meeting-confirm`, `merge-meeting-cancel`) with a live
`MeetingMergePreflightSummary` showing chronological order and warnings for
affected source notes, a capture report that is not kept, open and completed
to-dos of the current summary, retired transcript edits, archived issue links and
confirmed Radar items that move to the merged meeting. When either part is still
owed a transcript or voices, the banner is absent and the sheet asks to finish or
retry it first. When only one part still has its audio and the other has a
transcript, the banner is absent and the sheet says that improving the merged
meeting would erase that transcript. When either meeting is or may be synced, or while
iCloud sync is on, the banner is absent and the sheet says that synced meetings
cannot be merged and why. When this Mac never
had the audio of either meeting, the banner is absent and the sheet says that it
may be on another Mac. `MeetingDetailModel.mergeWithMeeting`
releases the active playback lease synchronously before invoking `MergeMeetings`
(which reserves both directories, acquires `MeetingAudioDirectoryLock` in
lexicographic order, acquires `.audioMerge` exclusive storage access, pads both
channels to exact `delta` via `AudioChannelConcatenator`, and commits atomically),
then `AppServices.requeueSummary(of:)` queues the new summary and wakes its
worker. It navigates to `target` when started from `source`, or restores playback
on failure. `MergeMeetings` refuses, leaving both meetings unchanged, when the
configured recordings folder is missing, when a meeting's audio folder holds no
readable channel, when an interrupted capture is not recovered, when writing the merged channels
would leave less space than a recording needs to start, or when a
written channel is shorter than its inputs, each part checked on its own. `delta` is never earlier than the end
of the first transcript. Merged channels are 16-bit unless an imported PCM input
is deeper, and use the higher sample rate and channel count of the two inputs.

## Date filter in Ask and ⌘K

An answer limited by date shows its dates in a chip (`ask-date-filter-*`,
`palette-date-filter`), and its copied Markdown names them. Pressing the chip
asks the same question over every meeting in place of that answer, without
spending another Pro use or touching the draft. An empty range names its dates
and offers **Search all dates**. If the wider search fails, the dated answer
stays; ⌘K shows why in `palette-date-filter-error`.
