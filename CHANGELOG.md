# What's new in Portavoz

Public releases are summarized first; the dated ledger keeps every
user-visible change in the order it landed. Contributors: add one short,
catchy entry for every user-visible change — feature name + what it gives you.

## January 2, 2027

- **🔐 Stronger Keychain protection on Mac** — your tokens, license and voice keys move to the Data Protection Keychain and stay available while your screen is locked. They no longer move to a new Mac with Migration Assistant: deactivate your license on the old one first, then enroll your voice again.
- **🔄 No more meetings lost between Macs** — long meetings that an older Portavoz skipped now arrive through iCloud sync, older uploads are replaced with encrypted ones, and the privacy receipt says "encrypted on your Mac" only when that is certain. Update Portavoz on all your Macs.
- **🗓️ Ask understands dates** — "What did I commit to this week?" or "¿qué decidimos ayer?" now answers only from those days and shows the dates it used, with one click to search everything.
- **🧠 Steadier Apple Intelligence summaries on macOS 27** — when a meeting is too dense for the on-device model, Portavoz again retries in smaller pieces instead of failing the summary.
- **🌐 Exports in one language** — Markdown, PDF, Gist, vault notes, email digests and subtitles use English or Spanish headings, dates and labels to match the text they carry, and count "1 speaker" correctly.
- **🔢 Numeric replies stay in your transcript** — short spoken answers that are just numbers (like "50.", "2027.", or "$1.500.000") are no longer dropped as microphone noise when captured confidently, while lone letters, repeated-digit loops and stray punctuation are still filtered out.
- **🎬 Caption-sized subtitles** — long SRT and WebVTT captions now split at sentences, commas and pauses into cues of about six seconds and two lines.
- **🧭 Cleaner recurring topics in Insights** — recurring topic cards now open the latest meeting where the term came up, filter out weekdays, months, and language names in English and Spanish, and stop showing participants' first or last names even with accents.
- **📅 Accurate "next weekday" due dates** — "next Monday" and "el próximo viernes" no longer land a week late, unclear phrases show the spoken words beside the date, and live cards give the same date as summaries.
- **🛡️ Safer batch audio compression** — recordings from the last 7 days keep their original audio unless you confirm, and the AAC tooltip now says what you give up.

## 2.6.0 — December 24, 2026

**Merge split calls, lighter audio, and macOS 15 Sequoia.**

- **🌲 Now on macOS 15 Sequoia and later** — Portavoz runs natively on macOS 15 Sequoia with local Parakeet/Whisper/Cohere transcription, diarization, search, and Ollama/MLX summaries, while Apple Intelligence, Apple Speech, and live transcript translation stay ready on macOS 26 Tahoe+.
- **🔗 Merge split meetings & lighter audio lifecycle** — join a dropped or crashed call back into one meeting with audio, transcript, notes, and a fresh summary; compress recordings into voice-tuned crash-safe AAC (~74% smaller), set automatic compression and day-based retention while keeping transcripts and search intact, clean up leftover audio folders to Trash, and keep disconnected custom folders safe.
- **🎯 Cohere Transcribe 2.0, typed glossary & cleaner calls** — opt into Cohere Transcribe 2.0 FP16 for Re-transcribe and audio imports backed by FluidAudio 0.18.7, tag Vocabulary entries as Term, Person, Organization, or Product in your chosen order, and get word-accurate speaker switches, Bluetooth/dropout alignment, and steadier recording with large local MLX models.
- **🧭 Calmer Today, Markdown tables & faster navigation** — Today focuses on **Mine** vs **Team** to-dos without calendar clutter, meetings add a sticky section jump bar and reliable import summary retries, Markdown pipe tables render cleanly across summaries, Ask, ⌘K, and PDF/Slack/Notion exports, and **Dismiss all** clears suggested automations in one confirmed click.
- **🪟 Solid or Glass surfaces, recent search & sharper Settings** — switch between macOS Glass and crisp Solid surfaces, recall and filter recent Library/⌘K searches (with private screen-share exclusion on ⌘K and live language updates on the mini panel), and navigate Settings cleanly in Light Mode and with the keyboard.
- **🔐 Signed Sparkle updates & polish everywhere** — updates ship with Sparkle 2.11.0 signed appcast feeds, Pro taste slots are never spent when features cannot run, offline-grace verification shows clear recovery copy, trimmed meetings keep syncing, and external alerts reopen a closed window.

## 2.5.0 — December 17, 2026

**Local-first Pro, encrypted sync, and privacy controls.**

- **⭐ Portavoz Pro & 5-meeting Pro taste** — try Live Apuntador, live ES↔EN translation, Ask across your whole library & Memory Graph, custom Recipes, the MCP live window, vault sync, and iCloud sync on 5 meetings or days with no credit card, or unlock Pro with a one-time license key in Settings › Pro; early users keep Pro free until March 15, 2027, while core recording, transcription, playback, single-meeting Ask, exports, GitHub, Linear, and Shortcuts stay free forever.
- **🔐 Encrypted iCloud sync & Spotlight privacy** — meetings synced to iCloud are encrypted on your Mac before upload (with per-meeting keys in CloudKit encrypted fields for large meetings), Spotlight and Siri let you choose titles only, summaries, or full transcripts (excluding sensitive meetings even during import), and remembered voices ask for consent and retention.
- **⏱️ Live call timeline, closed-loop issues & MCP live window** — copy a chronological call timeline with wall-clock timestamps and markers in one click, check remote GitHub and Linear issue status on demand from Radar with one-click Mark done and Pre-Meeting Brief follow-ups, and optionally let local MCP clients read a bounded live window of your active call.
- **🛡️ Resilient recording, disk-full protection & database safety** — Portavoz checks free disk space before and during capture with clear floating HUD alerts, preserves live captions and notes if post-stop transcription fails, picks up calls joined after Record (including Bluetooth and Safari), backs up your library before schema upgrades, and shares long meetings with audio via streaming `.portavoz` archives.
- **🤖 Reasoning-ready BYOK & script-safe CLI** — OpenAI-compatible providers discover `/models` in Settings, adapt automatically to reasoning models, and keep API keys bound to their host; `portavoz-cli` adds standard non-zero exit codes, stderr errors, live app sync on saved summaries, and safer Shortcuts recording handoffs.
- **⚖️ Fair Source license & polish everywhere** — Portavoz 2.5.0+ ships under FSL-1.1-MIT (converting to MIT after two years; versions through 2.4.0 stay MIT), keeps speaker names and fixes across Re-transcribe with steady transcript scroll, tightens microphone and paywall checks, and completes Spanish localization.

## 2.4.0 — December 3, 2026

**Names first, models that fit your Mac.**

- **🏷️ Names before the summary** — a remembered voice or a 1:1 calendar invite names the speaker before the summary is written, so it says "Ana" instead of "S1", with one-click Undo; names it isn't sure about wait as ready-made suggestions in the meeting and in Today, where you can name S1 right beside its to-do, and Suggest names runs on the engine you chose.
- **🧠 Built-in models that fit your Mac** — pick one of four verified local models by memory, from Compact · Qwen3.5 4B to Maximum · Qwen3.5 35B, pause or resume its download, and keep summarizing with the model you have until the new one is verified.
- **✅ Summaries you can trust** — Decisions lists only what the meeting agreed on, local models report running out of room instead of dropping sections or to-dos, and your vocabulary fixes misheard names in the summary.
- **📝 Learned spellings** — fix a misheard word once and tick **Remember for future meetings**; Portavoz corrects it in later transcripts, including the recording you just stopped.
- **🗣️ One person, one voice** — voices are numbered in the order they speak, and a voice split in two offers a one-tap merge.
- **📅 The right meeting and the right apps** — back-to-back calls pick up the meeting you are joining, declined meetings are never suggested, more call apps are recognized while chat apps stay out unless you are in a call, and the mini panel drags anywhere.

## 2.3.0 — November 30, 2026

**Sharper briefs, live signals, your tools.**

- **📋 Executive Brief, due dates & new templates** — summaries open on a scannable Executive Brief (overview, decisions, and to-dos with owner and due-date chips), add built-in **Design / ADR**, **Client / Sales**, and **Weekly Sync** templates with automatic pre-detection, cite sources across blockers and open questions, and copy cleanly for Slack, Notion, and Email.
- **🌐 Bilingual citations & stronger long-meeting summaries** — cross-language summaries keep verified clickable `[E#]` sources naming who spoke beside the timestamp, Apple Intelligence extracts structured decisions, commitments, blockers, and `[E#]` tags per chunk before reducing, embedded MLX gains hierarchical chunking for >60 min calls and automatic JSON repair, and local note budgets expand to 1,600 characters while prioritizing marked notes.
- **✨ Proactive live Apuntador & calm signals** — recording uses a slim editorial header, promotes the live summary to its own **Summary** tab, adds one-click **Decision / Action / Question** note markers (`⌃⇧D/A/Q`), surfaces a calm single-slot signal strip for commitments, decisions, language switches, talk balance, and calendar wrap-ups, supports one-click Apuntador activation with past-meeting memory and local Ollama/MLX answers, brings live translation and cards into the floating HUD and menu bar, and links passive call nudges to active calendar events with a **Mini-panel** start option.
- **📌 Linear issues & automatic Markdown vault sync** — create cited Linear issues right beside GitHub issues from Meeting Detail action items with review-first confirmation and Keychain API key management, or enable opt-in automatic Markdown vault sync (Obsidian / Logseq) in Settings › Your data without ever overwriting your own notes outside Portavoz's managed block.
- **⚡ Faster & smoother** — diagnostics exports, sync cleanup, CLI linking, and audio checks stay off the main thread, and the landing page ships faster WebP captures.

## 2.2.0 — November 29, 2026

**Who said it, everywhere.**

- **🗒️ Notes in the margin** — each decision and commitment sits beside the transcript line that produced it, with who asked, who owns it and when it's due; the margin splits into Marginalia, Apuntador and People, and your edits to the transcript reach the Voices table, strips, brief and Ask.
- **🎙️ Recording as a live stage** — a big clock, who is speaking now, a strip of who spoke when up to a red "now" edge, Apuntador beside the voices, and a footer naming your microphone, call-safe capture and language; the menu bar shows the live meeting too.
- **📞 One-click "Record call?"** — Portavoz notices a call starting in Zoom, Teams, Slack, Discord, Webex, FaceTime or a browser, even without a calendar event, and offers a calm banner to start recording.
- **🗣️ Ask answers with who said it** — an answer reads like a page, with who said each quote, when, and a Play moment button, plus follow-up questions ready above the composer.
- **📅 Radar by due date** — To review opens on columns from Overdue through next week, and each suggestion says who said it and who owns it, ready to confirm without leaving Radar.
- **⌨️ Back, forward and the keyboard everywhere** — ⌘[ and ⌘] step between Today, Ask, Insights, Radar and your meetings, arrow keys walk tab rows, and every icon-only control speaks to VoiceOver.
- **⚡ Faster, lighter, safer** — instant launch and faster search in big libraries, less memory on long meetings, recording that recovers instead of stalling, owner-only files and HTTPS for external models.

## 2.1.0 — November 22, 2026

**Voices first, on paper.**

- **🖋️ Ink on paper** — warm paper and ink in light and dark, a soft serif for titles, and a new three-strand icon: colour now means something, with amber for you, a hue per voice, red only for the live moment and green for what Portavoz wrote.
- **⏳ Count down to your next call** — Today opens on your next meeting with who's invited, what each person said last time, Record (⌘R) and Open brief, then who spoke today on an hour axis and the to-dos that say who asked for them.
- **⏱️ See who spoke when** — every meeting carries a flat voice strip, and each meeting page gets a Voices table with share, talk time, turns and Only; big meetings keep you and five voices in colour.
- **📜 One page per meeting** — date, serif title and summary as a lede, a transcript in chapters with who spoke in the margin, and a player docked along the bottom, all in one scroll that fits any window.
- **🧭 Back, forward and where you came from** — the meeting title bar shows "Today › Meeting name" with back and forward (⌘[ and ⌘]), and reopening a meeting resumes where you stopped listening.
- **🧘 Easier to read, calmer to watch** — secondary text in a darker ink, time codes in one mono face, and Reduce Motion respected across recording, onboarding, captions and Ask.

## 2.0.0 — November 15, 2026

**All about your meetings.**

- **🎙️ Dictation moved to Secreteo** — global dictation is now its own app; your old dictation history stays on this Mac until its retention period ends, or until you delete it in Settings › Your data.
- **🪶 Recording takes less of your Mac** — the recording window no longer redoes its layout many times a second for the mic meter, the clock and each new caption.

## 1.5.1 — November 12, 2026

**Lighter on your Mac.**

- **🔒 Keep speech models ready** — shared Parakeet models stay on disk while a meeting, dictation or command-line transcription still uses them.
- **🪶 Lighter model checks** — verifying a downloaded model no longer loads the whole file into memory.
- **🪶 Refine stays light on long recordings** — checking a long audio file before Refine no longer holds the whole file in memory.
- **📦 A lighter download** — Portavoz now ships without its debug symbols, so downloads and updates are smaller.

## 1.5.0 — November 5, 2026

**Download a model once.**

- **📦 Download a model once** — models now live in one folder every build and app on your Mac can share, and yours move there without downloading again.
- **🧩 See who shares your models** — Settings lists the models on this Mac, how much room each takes and which other apps use them.

## 1.4.0 — November 5, 2026

**One dictation app at a time.**

- **🤝 One dictation app at a time** — if another app handles dictation on your Mac, Portavoz says so in Settings and the menu bar, never pastes twice, and lets you switch back with one click.
- **📝 What changed, before you update** — the update window now shows the notes for the new version.
- **💬 Short answers stay in** — a quiet “Sí”, “OK” or “De acuerdo” into your microphone stays in the transcript instead of being dropped as noise.
- **🧠 Thinking models answer cleanly** — Ollama and cloud models that reason before answering no longer break your summary or leak their reasoning, and say so plainly when they run out of room.
- **🔒 Recording notifications stay with their call** — a withdrawn call-ended question stays dismissed, and an old notification cannot stop a newer recording.
- **🍺 Clean Homebrew installs** — installing or upgrading Portavoz with Homebrew no longer prints a deprecation warning.

## 1.3.0 — October 31, 2026

**Dictation that writes it the way you mean it.**

- **✨ Polish and recipes** — a Polish text mode fixes grammar, punctuation and false starts with your summary engine on this Mac, and recipes shape it: Formal, Friendly, Bullet list, Concise or your own.
- **🪄 Rewrite anything you select** — select text in any app, pick Polish or a recipe from the menu bar or with ⌃⌥⌘R, or just say how, then check the preview and press Return.
- **✏️ Fix it by voice, once** — start a dictation with “change Friday to Monday” to correct only what Portavoz just pasted, and press Always write so it spells that word your way from then on.
- **🎯 Parakeet Ultra by default** — dictation switches to the more accurate model as soon as you download it from Settings or onboarding; nothing downloads on its own.
- **🌐 English ↔ Spanish, on your Mac** — translate a dictation as it pastes, read a meeting's transcript in the other language, and export it translated.
- **🗂️ Your dictations, if you want them** — an opt-in private history you can search, ask about in either language, add to a meeting's notes, share with local agents, count in statistics and drive from Shortcuts.
- **🎙️ Meetings that know who spoke** — a remembered voice that clearly matches names the speaker (one Undo clears it), lookalike voices stay quiet, and summaries come Concise, Standard or Detailed with renames applied right away.
- **🔈 Cleaner meetings** — speaker echo stays out of your microphone, Refine skips silence and stops inventing words, a quiet call asks whether it ended, transcripts keep their question marks, and the player skips dead air, jumps where you click and can cut a silent tail.
- **📥 Also** — the command-line tool and MCP server ship inside the app, capitals that fit the sentence, and Spanish all the way.

1.3.0 requires macOS 26 Tahoe. Macs on macOS 15 Sequoia or earlier keep 1.2.0.

## 1.2.0 — October 20, 2026

**Dictation that keeps up with you.**

- **🎯 Parakeet Ultra for dictation** — an optional, more accurate dictation model (a 613 MB download you can cancel) with a third fewer word errors and much better mixed English and Spanish; meetings keep using Parakeet.
- **🎙️ It hears your first word** — the microphone opens the moment you press the shortcut, even while the model loads, and an hourglass tells you to keep talking; optionally load the model at launch and add start/stop sounds.
- **🌐 Hold Fn to dictate** — hold Fn, Right Option or Right Command while you speak and let go to paste; shortcuts with those keys keep working, and Fn never ends a dictation you started another way.
- **⏸️ It stops when you do, and never pastes silence** — turn on "Stop after a pause" to finish hands-free, while a tiny on-device voice detector keeps silence and background noise out of your text.
- **↩️ Paste last** — dictated into the wrong place, or the text couldn't be sent? Paste it again within 15 minutes from the menu bar or ⌃⌥⌘V; it lives only in memory and is forgotten when your Mac sleeps or locks.
- **📍 A dictation strip that stays out of the way** — it opens under your text cursor, drags anywhere, can shrink to a floating sound wave and timer, and "not verified" notices close by themselves.
- **📥 Also** — an audio import queue for several files at once, "new line" and "new paragraph" by voice, credits for every on-device model, and clearer recovery when a download needs more disk space.

1.2.0 is qualified on macOS 26 Tahoe. Portavoz 1.1.0 is the last release officially supported on macOS 15 Sequoia.

## 1.1.0 — September 17, 2026

**Less noise, one place for everything.**

- **🗨️ One Apuntador, always visible** — a chip beside the assist tabs says Listening, Questions only, Off or Unavailable with the one action that changes it; Settings shows the same status, and setup introduces Apuntador, Radar and Automations in one step.
- **📣 One line of status while you record** — the recording bar keeps Translate, Apuntador and Catch me up in view, tucks the rest into a More menu, and replaces a stack of banners with the one notice that matters now.
- **🗂️ The meeting page fits your screen** — summary, commitments and notes take only the space they need so the transcript gets the rest; People, Apuntador and Chapters share one side column with a lens picker; privacy and action history sit in a small chip under the title.
- **🌅 Today leads with your next meeting** — the next call is the hero with its countdown, brief and record button; Ask is a field with three ready questions; Ask, Radar and the library lost their clutter.
- **⚙️ Settings, seven panes and a window you can resize** — voice and Apuntador live with Intelligence, sync and background activity with Your data; every automation shows its switch and when it last ran.
- **🎯 Plainer words, one icon per idea, warnings unlike errors** — "sources" instead of "evidence", "activity" instead of "receipts", one privacy line instead of five, a single icon for each concept, and an orange circle for "keep an eye on it" versus a red triangle for "stopped".

## January 1, 2027

- **🛡️ Web Ask stays on the public web** — a link whose name points to a private address on your Mac or your local network is blocked.

## December 30, 2026

- **🎁 Early-user Pro fix** — people who installed v2.4.0 between December 15 and 17 now keep Pro free until March 15, 2027 as promised.
- **🔒 Local model requests skip system proxies** — Ollama and localhost BYOK calls now connect directly without using system HTTP/PAC proxies, caches, cookies, or saved credentials.

## December 29, 2026

- **🧠 Reasoning models answer in Apuntador** — when your own model runs out of tokens before answering, Apuntador asks again with more room, and Settings tells you once if that runs out too.
- **📅 Link a meeting to its calendar event** — pick, change or remove the event of any recorded meeting from its header, so a one-to-one gets the right name suggestion even when invites overlapped.
- **🎧 Late calls join the recording** — when Portavoz is capturing your meeting apps directly, Zoom or a browser or chat call that starts after Record now joins within seconds, and its name appears on screen. Dia, Vivaldi, Opera and Comet are now recognized.
- **🔲 Clearer dividers with Increase Contrast** — section dividers on Today, onboarding, the command palette, Ask, audio imports and the menu bar grow stronger when macOS Increase Contrast is on.
- **🌐 Complete Spanish copy & keyboard-ready voice strips** — recovery, automatic local rules, and the Ask meeting picker now stay translated in Spanish, voice turn strips work under keyboard navigation (Return/Space), and the Mirror card drops its footer tagline.
- **🧳 Deleted meetings leave the backups too** — the copies Portavoz makes before updating your library now go when you permanently delete a meeting, expire after 14 days, and can be seen and deleted in Settings › Data & privacy. A backup that may be your only good copy stays until you delete it.
- **🧱 Sturdier shared files, web links, and sync** — a damaged `.portavoz` file with impossible times is refused instead of crashing the app, Ask only opens public web addresses, provider addresses can’t carry a password, and turning on sync right at launch no longer quits Portavoz.
- **🗄️ Restored libraries open again** — Portavoz now opens a library copied or restored without its `-wal` file, unless what is left is damaged, and the CLI and MCP say how to fix the copy. Changes made just before copying may be missing, so quit Portavoz and copy the `.sqlite`, `-wal` and `-shm` files together.
- **🧹 Search history clears cleanly on disk** — clearing your recent searches now wipes their text from your library file too, and turning history off asks whether to keep or clear the ones you saved.
- **🛡️ Renamed Ollama cloud models stay out** — listing the models of a local server no longer offers a cloud model saved under another name, and Ollama on a port of your own gets the same check before any meeting text is sent.

## December 25, 2026

- **☁️ Ollama cloud models stay out** — Portavoz no longer lists, recommends, or uses Ollama models that run on Ollama’s servers, so your meeting text can’t leave through a “local” engine. If you had picked one, Settings and your summaries now say so.

## December 23, 2026

- **💽 An unplugged recordings folder stays put** — while your custom folder is disconnected, Portavoz won't move recordings elsewhere, going back to the default folder asks first, and Settings notices as soon as you plug it back in.
- **🗜️ Compression skips busy meetings** — bulk and automatic compression pass over a meeting being re-transcribed instead of waiting for it.
- **📄 PDF tables that fit** — wide tables stay inside the margins and a header never ends a page alone.
- **🎟️ Pro tastes only when they work** — Catch me up and Suggest a question never use a taste slot when they can't run, nor does iCloud sync when it can't be turned on, and a license that needs an online check says so instead of showing prices.
- **🎯 Cohere 2.0 by name, on time** — Re-transcribe and imports name the model they use, and words keep their timing after a stretch Cohere couldn't align.
- **🪟 Alerts bring Portavoz back** — reminders, call-ended alerts, Spotlight results and shared meetings reopen a closed window, and the mini panel follows your language right away.
- **🙈 ⌘K stays private** — the command palette asks macOS to leave it out of shared screens, like the mini panel.
- **📚 Vocabulary in your order** — typed entries keep the place you gave them, and come before plain terms when a long list has to be cut.
- **🙋 Yours to do, Mine or Team** — Today opens on your own to-dos and keeps everyone else's one click away, says "You asked" when you gave the task to someone, and dates to-dos from other days.
- **📅 A calmer Today** — birthdays, declined meetings, duplicate invites and empty briefs stay out, and today's unheard recordings lead **Pick up where you left off**.
- **🧹 Dismiss all** — clear every suggested automation from the last 14 days at once, after confirming exactly how many.
- **🧭 Find your way in a meeting** — jump to Summary, Transcript or Notes from a bar that stays in view, tick to-dos right in the summary, open what was cut with **+N more**, and see why a translation failed.
- **🎯 To-dos for the right person** — summaries keep who promised what to whom, and list a misheard name only once.
- **📥 Imports that finish their summary** — an imported file gets its summary even if the Mac runs low on memory, you start recording or you quit Portavoz halfway; if it still can't, the meeting offers a retry.

## December 22, 2026

- **🔗 Merge split meetings** — a call that dropped or crashed becomes one meeting again: audio, transcript and notes joined in order, with a fresh summary. Portavoz offers it when the same meeting resumes within 30 minutes.
- **🔄 Trimmed meetings keep syncing** — once your other Mac updates, meetings you trim a silent tail from can reach it with their summary and Apuntador cards, as long as those cite only what you kept. Renaming a speaker also updates the summary after a trim.
- **🛡️ Steadier recording with large local models** — MLX models above 4.5 GB no longer load while you record: an installed Compact answers live, in Ask and Interview Assist too, and your model writes the summary afterwards. Recommendations leave more memory free (Balanced on 16–47 GB Macs), and Re-transcribe clears "Needs attention".

## December 21, 2026

- **🧹 Clean up leftover audio folders** — Settings › Data & privacy › Recordings now finds meeting audio that no meeting in this Mac's library uses and moves it to the macOS Trash once you confirm; other files and anything from the last 24 hours stay put. If another Mac shares the folder, its recordings can be included.
- **🗣️ Summaries that follow your corrected voices** — merging two voices while the summary is still being written now gives you one with the merged speakers instead of none, and your post-meeting Shortcut gets the same corrected transcript.
- **🗓️ Automatic audio compression & day-based retention** — Settings › Data & privacy › Recordings now lets you automatically compress older meetings after 7 or 30 days and optionally delete old audio after 30, 90, 180, or 365 days while keeping every transcript, summary, voice strip, note, and search result intact (always asking for confirmation with the exact meeting count before enabling or shortening deletion).
- **🗑️ Permanent delete never leaves audio behind** — if a meeting's audio can't be removed, the meeting stays in Recently deleted and tells you so, instead of vanishing while its recordings stay on disk.

## December 20, 2026

- **🎙️ Cleaner calls with speakers & short replies** — a reply you give over background music stays yours instead of moving to the other side unless the other person was speaking right then, short replies that share a few common words with the call are no longer dropped as echo, and quick "mm-hmm" or "sí" backchannels no longer break up a remote speaker's sentence or turn count.
- **💾 See your audio footprint & compress past meetings in one click** — Settings › Data & privacy › Recordings now shows how much room meeting audio takes on disk, estimates how much you can reclaim from uncompressed recordings, warns if a custom recordings folder is unplugged, and lets you compress existing meetings in a cancellable batch that keeps running even if you close Settings.
- **🗜️ Much smaller, crash-safe compressed audio** — compressing a meeting now encodes voice-tuned AAC (about 74% smaller than before, and over 90% smaller than raw recordings), publishes safely through staged files so an interrupted compression recovers automatically instead of getting stuck, and keeps Refine fast by trusting the compressed file's checksum.
- **🗣️ Sharper speaker switches when Portavoz transcribes after you stop** — recordings without live captions, or whose live transcript is recovered, now split a line two people share by real word timestamps instead of guessing by duration, so quick replies land on the right speaker.

## December 19, 2026

- **🗣️ Sharper speaker switches with Cohere 2.0** — when you Refine or Import with Cohere Transcribe 2.0 and two people share one transcript line, Portavoz splits it by real word timestamps instead of guessing by duration, keeping quick replies and Japanese/Chinese text on the right speaker.
- **✂️ Word-accurate transcript splits after audio gaps** — when a recording hits a real dropout (`>= 0.5 s`), Parakeet and Cohere 2.0 now split sentences by exact word timestamps instead of guessing by duration, brief micro-gaps stay unbroken, and Japanese/Chinese text keeps every word intact.
- **🛡️ Catch repeated short dropouts & ride out brief disk stalls** — Portavoz now alerts you when repeated audio dropouts (over a tenth of a second each) add up to more than 2 seconds of lost audio, and gives system-audio capture a larger packet buffer so brief disk slowdowns don't cut off recordings early.
- **⏱️ Stay in sync across Bluetooth switches & audio hiccups** — microphone and remote audio now share one session clock, keep exact alignment through AirPods switches and call-app reconnects without spurious interruption warnings, and keep transcripts and speaker turns cleanly separated across any real dropout.
- **📚 Smarter vocabulary & typed glossary** — tag each Vocabulary entry as a Term, Person, Organization or Product: terms fix casing, split words (`fast api` → `FastAPI`), spoken dots (`node dot js` → `Node.js`) and close mishearings on the first meeting, people match only their exact name, and companies and tools are never named as speakers. Entries already on your list match exactly until you pick a type.

## December 18, 2026

- **🎯 Cohere Transcribe 2.0 (opt-in) & FluidAudio 0.18.7** — choose Cohere Transcribe 2.0 FP16 (Apache-2.0, automatic language detection, 16 GB+ RAM) under Settings › Audio & transcription for higher-accuracy post-meeting Refine and audio imports while keeping Whisper Turbo as the default, backed by FluidAudio 0.18.7 speech and diarization fixes.
- **🌲 Runs on macOS 15 Sequoia and later** — Portavoz now runs on macOS 15 Sequoia with local Parakeet/Whisper transcription, diarization, search, and Ollama/MLX summaries, while keeping Apple Intelligence, Apple Speech and transcript translation for macOS 26 Tahoe+.
- **🕘 Recent search history** — Library search and ⌘K remember recent queries on this Mac with instant filtering, ↑/↓ recall, per-item removal, and a switch to pause or clear history in Settings › Data & privacy.
- **🪟 Solid or Glass surfaces in Settings** — switch Portavoz between macOS Glass/System chrome and crisp opaque Solid/Flat windows, panels, sheets and popovers under Settings › General, while always honoring Reduce Transparency and Increase Contrast.

## December 17, 2026

- **📊 Markdown tables in summaries, Ask, and exports** — Pipe tables render as formatted, aligned, scrollable tables in meeting summaries, Ask replies, the command palette, and exported PDFs/Slack/Notion digests.
- **🌞 Sharper Settings in Light Mode & with the keyboard** — Settings reads cleanly in Light Mode and Increase Contrast, arrow keys and Tab walk the sidebar, search field, and custom structure editor, Escape closes sheets, and VoiceOver announces selected models, tokens, and controls in context.

## December 15, 2026

- **🎙️ Microphone check before voice setup** — First Listen and voice enrollment ask for microphone access first and stop cleanly when you step back or skip.
- **🔕 No surprise paywall** — background Pro checks, recording starts and summaries redone after Refine no longer open the paywall over your work; a recording tells you once when Apuntador or translation was turned off.
- **🔑 Your API key stays with its provider** — changing the BYOK endpoint never sends your saved key to the new host.
- **💾 Clear disk-full alerts** — the floating HUD says when the disk is full or running low instead of reporting a microphone error.
- **🪟 Shortcuts bring Portavoz back** — starting or stopping a recording from Shortcuts reopens the main window when it was closed.
- **🇪🇸 Spanish that stays Spanish** — issue status badges, dates and floating banners follow your chosen language.
- **🎁 Pro free for early users** — if you used Portavoz before Pro, every Pro feature stays on, free, until March 15, 2027; Settings › Pro shows the date, and after it you still get the 5-meeting Pro taste: syncs Pro kept on switch off without using it.

## December 14, 2026

- **⭐ Portavoz Pro & 5-meeting Pro taste** — try Live Apuntador, live ES↔EN translation, Ask across your whole library & Memory Graph, custom Recipes, the MCP live window, vault sync, and iCloud sync on 5 meetings or days with no credit card, or activate a one-time Polar.sh license key in Settings › Pro. Every version released during your year of updates keeps Pro for good, and Settings shows the date. Asking one meeting, recording, transcription, playback, exact search, basic summaries, exports, GitHub, Linear and Shortcuts stay free forever, and a copy you build from source has everything.
- **🔐 Encrypted before it leaves your Mac** — every meeting Portavoz syncs to iCloud is encrypted on your Mac before upload; long meetings get their own key, kept in CloudKit encrypted fields, and the privacy receipt says so.
- **🙈 Private from the start** — exclude a recording from Spotlight and Siri while it is still importing, and check in any meeting's privacy receipt what they can see.
- **📜 Steady transcript scroll during edits** — transcripts near 200 lines now keep the same layout container for the current transcript revision so splitting, hiding, or restoring lines never rebuilds the list or shifts your scroll position.
- **🛠️ Script-safe CLI exit codes & stderr** — every `portavoz-cli` command (including MCP and benchmark subcommands) now writes errors to `stderr` instead of `stdout` and exits with standard non-zero status codes (`64` usage, `65` unreadable input, `69` unavailable capability, `1` failure), documented in `--help`.
- **🎯 Clearer file errors, steadier imports** — `portavoz-cli` spots a file that isn't audio before loading or downloading a model (exit `65`), says "cannot read" when permissions block it, and its semantic benchmarks exit `69` when Apple's language assets are missing; the import list in the app starts updating again after a read error once a retry succeeds.

## December 13, 2026

- **🔄 Live sync between CLI and app** — summaries and refinements saved with `portavoz-cli` now show up automatically in the open Portavoz window without restarting.
- **🏷️ Clean Undo for overlapping speaker names** — undoing an automatic speaker name that is part of another person's full name now removes it from the summary right away while keeping the longer name intact, even if summary regeneration cannot run.
- **🔍 You decide what Spotlight and Siri see** — pick titles and dates only, summaries, or summaries and transcripts in Settings › Data & privacy, and exclude a sensitive meeting from its More menu. New installs start without transcripts; yours keeps what it had.
- **💾 Disk-full protection while recording** — Portavoz checks free space on your recordings volume before and during capture, preserves already-written audio if the disk fills up, and shows a clear warning with shortcuts to Storage settings and your recordings folder instead of a generic capture error.
- **📦 Share long meetings with their audio** — a `.portavoz` file with audio is smaller and no longer fills your Mac's memory, and Portavoz warns you when part of the audio could not be included. Opening one needs this version or later; text-only files still open in older ones. VTT subtitles now show `&`, `<` and `>` correctly.
- **🛡️ Database upgrade & downgrade safety** — Portavoz now refuses to write to a library created by a newer app version with a clear update notice, backs up your library into `pre-migration/` before applying schema upgrades, and keeps read-only `portavoz-cli` / MCP commands strictly read-only.
- **🫱 Voices saved with consent** — remembering someone's voice now asks you to confirm they know and how long to keep it, and expired voices are deleted. Naming speakers by voice is a switch in Settings › Intelligence: off on new installs, still on if you already had voices saved.
- **🎙️ Safer Shortcuts recording handoff** — **Start recording** from Shortcuts and Siri now expires after 30 seconds if Portavoz hasn't finished opening, cancels when you trigger **Stop recording** or when the library cannot open, and reports its real status back in a dialog.
- **🎧 Calls you join after Record** — with Bluetooth headphones or Meeting apps mode, Portavoz now picks up a call that starts after you hit Record, Safari calls included, and offers one click to capture all system audio when it can't hear the others.
- **🤖 Reasoning-ready BYOK models** — external OpenAI-compatible providers no longer default to a retiring model identifier, can list available `/models` right from Settings, and automatically adapt to reasoning models that require `max_completion_tokens` and default temperature without leaking meeting text in errors.

## December 12, 2026

- **🛟 Recordings keep what they captured** — when a transcript can't be rebuilt after you stop, the live captions and notes you already had stay with the meeting; the raw recording is deleted only once its compressed copy has the same length; and a preserved recording is no longer flagged again at every launch.
- **🌐 Live translation stays on** — a caption that keeps growing no longer pauses translation with an error.
- **📞 The call banner comes back** — a banner hidden for a moment no longer goes quiet for the rest of the call.
- **🗣️ Truer speakers** — a short reply inside someone else's turn gets its own line, cancelling Re-transcribe no longer saves "no speakers", and the waveform lines up both sides of the call on one timeline.
- **🧠 Snappier local answers** — built-in models stop Ask, follow-up and Apuntador answers at each feature's length, and "Downloading…" no longer reappears after a model is ready.
- **📊 Insights that match the meeting** — Insights reads the same newest summary as the meeting page, and voice balance counts each person once per meeting.
- **📥 Imports with the right dates** — a "by Friday" in an imported recording resolves against the day it was recorded, not the day you imported it.
- **📁 Lighter folder sync** — automatic Markdown-folder sync no longer re-exports the whole library, stops as soon as you turn it off, leaves unchanged notes alone, and keeps Windows line endings.
- **🔑 Honest failures** — a key the Keychain refuses to delete is reported instead of shown as removed, Export all meetings is disabled while a backup recovery is unresolved and opening Your data retries it, and a failed Remove of the command-line tool says so.
- **🇪🇸 More of the app in Spanish** — six leftover English phrases are translated, the next meeting's time on Today follows the app language, and new custom summary structures start with section names in your language.
- **⌨️ A CLI scripts can rely on** — `portavoz-cli` exits 64 on a usage mistake and 1 on a failure with the reason on stderr, answers `--help`, rejects an option left without its value, reads tracker tokens from stdin, writes exports atomically and owner-only, fails `models verify` on a damaged model, and `meetings show` prints the names you gave each voice.
- **🔗 Sturdier links and sources** — GitHub issue links match whatever casing the repository uses, and Web sources in Ask decode symbols and accents correctly.
- **🏷️ Renames keep other people's full names** — renaming José to José Pérez no longer turns a "José Luis" in the summary into "José Pérez Luis", whether you type the name, accept a suggestion or name a voice.

## December 11, 2026

- **🧊 No more frozen meeting page** — scrolling down to the transcript, or opening a meeting from an Ask citation, no longer leaves the window stuck on a meeting whose lines carry notes or decisions.

## December 4, 2026

- **⏱️ Live call timeline & opt-in MCP live window** — copy the chronological call timeline so far (real wall-clock timestamps, speakers, and `[Decision]`/`[Action]`/`[Question]` markers) in one click from the recording More menu or mini panel without interrupting capture, or opt in under Settings › Automations › Command-line tool & MCP so local MCP clients can read a bounded live window of the active call.
- **🔁 Closed-loop issue follow-ups** — GitHub and Linear issues exported from Portavoz stay linked to your confirmed commitments in Radar with remote status badges, an on-demand **Check issue status** button logged in your local privacy activity ledger (never auto-polling), one-click **Mark done** when an issue closes remotely, and open, overdue, or recently closed follow-ups surfaced in your Pre-Meeting Brief with a jump to the exact transcript moment.
- **⚖️ Fair Source license** — new versions are published under FSL-1.1-MIT: use, change and share Portavoz for anything but a competing product, and each version becomes MIT two years after release; versions through 2.4.0 stay MIT.
- **↩️ Your fixes survive Re-transcribe too** — a name you change while it runs, voices you merged and lines you moved to another voice are what carry over, and an automatic name keeps its Undo.
- **✍️ Name a voice in one click** — click S1 to name it: pick from people you already named, invited or remembered as you type, catch a misspelling with "Did you mean…?", and press Listen to hear who it is; click the voice's strip to play the turn there.
- **🏷️ Names survive Re-transcribe** — re-transcribing a meeting keeps the names you gave each voice, and any voice it finds anew gets the same automatic naming as a fresh recording.

## December 3, 2026

- **⚡ Instant speaker jumps in long meetings** — clicking a speaker or jumping deep into a long meeting with margin notes no longer freezes the window or spikes CPU, and audio playback stays light instead of re-measuring the toolbar and player at 5 fps.

## December 2, 2026

- **🏷️ Names before the summary** — when a remembered voice clearly matches, or a 1:1 calendar invite leaves only one person it could be, Portavoz names that speaker before writing the summary, so it says "Ana" instead of "S1"; one click undoes it everywhere, and names it isn't sure about wait as ready-made suggestions in the meeting and in Today.
- **✅ Decisions that were actually decided** — with the built-in templates, Decisions now lists only what the meeting agreed on, naming who decided when it was said; proposals and debates that never landed move to Open Questions when the template has that section, and commitments stay in your to-dos.
- **🪟 Drag the mini panel anywhere** — grab the clock row of the floating recording panel (or the call and meeting banners) to move it; the mini panel remembers its spot for your next recording and stays on-screen when you change displays.
- **🪪 Suggest names works even when your local engine isn't ready** — if the Ollama or Built-in model you picked isn't running or downloaded yet, Suggest names falls back to Apple Intelligence on your Mac instead of stopping at a setup error, and overlapping calendar events no longer make it guess the wrong person.
- **✏️ Safer naming from Today** — naming a speaker from Today never overwrites a name you already set in the meeting, refuses a name that's taken in that meeting or is your own, and tells you what went wrong instead of closing as if it saved.
- **📅 The right meeting for back-to-back calls, and chat apps stay out** — joining your next meeting a few minutes early now picks up its title and attendee names instead of the one wrapping up, recordings started in a waiting room or during an overrun still get their meeting's names, meetings you declined are never suggested, and WhatsApp, Signal, Telegram, Loom and other chat apps are recorded only when they are already in a call as you start recording, so their notifications and voice notes stay out.
- **🎯 Learned spellings now fix live recordings, safely** — words you teach Portavoz from transcript edits now also correct a normal recording's transcript when you stop, prefer the language you taught them, and are never learned from everyday words or accent-only edits like "esta → está"; teaching the opposite fix replaces the old one instead of swapping words back and forth.
- **⏸️ Pausable model downloads that keep summaries working** — pause, resume or cancel a built-in model download from Settings › Intelligence, keep summarizing with the model you already have while a bigger one downloads (it switches over once verified), and see clearly which models fit your Mac's memory before you start.
- **🧾 Local summaries never quietly lose sections or to-dos** — when a built-in or Ollama model runs out of room, Portavoz now reports it instead of saving a summary missing its last sections or action items, one odd to-do no longer erases the rest, short to-dos like "Deploy — S1" stay, and Spanish vault exports list **Pendientes**.

## December 1, 2026

- **📝 Remember misheard words from your transcript edits** — fixing a misheard word or short phrase in a transcript now offers an opt-in **Remember for future meetings** checkbox that automatically corrects that exact spelling on future transcripts and feeds your glossary, with one-click removal in Settings › Audio › Vocabulary.
- **📅 Cleaner calendar matching for back-to-back calls** — active-call titles and speaker name suggestions now match only the calendar event genuinely in progress or about to start (5 minutes early for the call prompt, 15 minutes early or 10 minutes late for name suggestions), excluding all-day entries and preventing adjacent meetings from bleeding attendees into the wrong call.
- **📞 Broader call-app detection & cleaner mute handling** — Portavoz now recognizes native calls and helper processes across WhatsApp, Signal, Telegram, Tuple, RingCentral, Dialpad, GoTo, 8x8 Work, Loom, Lark/Feishu, and Gather, and keeps microphone warnings quiet while you are muted.
- **✏️ Name S1/S2 speakers right from Today** — open to-dos tied to an unnamed speaker now offer a one-click **Name S1** popover right on Today with their transcript quote and one-tap calendar/remembered-voice suggestions, updating every matching to-do and summary immediately without leaving the screen.
- **🪪 Suggest names works with every local engine & instant 1:1 calendar matches** — **Suggest names** now runs on your chosen engine (Built-in MLX, Ollama, or Apple Intelligence) instead of requiring Apple Intelligence, and in 1:1 meetings with a single unnamed speaker and calendar attendee it suggests the match instantly without even calling a model.
- **🧠 Choose your built-in MLX model by RAM** — Settings › Intelligence now lets you pick between four verified Apache-2.0 local models (**Compact · Qwen3.5 4B** for 8 GB+, **Balanced · Qwen3.5 9B** for 16 GB+, **Large · Gemma 4 26B MoE** for 24 GB+, and **Maximum · Qwen3.5 35B MoE** for 32 GB+), highlights the best fit for your Mac, and lets you remove older unused models directly.
- **🛡️ More reliable local summaries & clean vault exports** — built-in local models now guard against repetition loops, tolerate minor JSON evidence glitches instead of failing the summary, strip raw `[E#]` tags and filler to-dos cleanly, and Markdown vault exports no longer duplicate the Action Items list.
- **🔤 Your vocabulary fixes misheard names in summaries** — names and terms you add in Settings › Vocabulary are now treated as the preferred spelling, so a summary writes "Portavoz" or "Parakeet" even when the transcript heard "Porta voz" or "Para kit".
- **🗣️ One person, one voice** — voices are numbered S1, S2… in the order they first speak, and when someone's short replies were split into a second voice, the Voices table offers "Same voice as S1 — merge"; one tap folds every line back, and "Separate" on the other voice undoes it any time.
- **🧹 Cleaner copied summaries** — copying or exporting a Spanish summary lists **Pendientes** once instead of twice, a to-do no longer repeats its owner ("S4 documentará… — S4" now reads "Documentará… — S4"), and the overview stops restating the decisions listed right below it.

## November 29, 2026

- **📌 Linear issues & automatic Markdown vault sync** — create cited Linear issues right beside GitHub issues from Meeting Detail action items with the same review-first confirmation flow and Keychain API key storage, or enable opt-in automatic Markdown vault sync (Obsidian / Logseq) in Settings › Your data without ever overwriting your own notes outside Portavoz's managed block.
- **📚 Stronger long-meeting summaries on Apple Intelligence & MLX** — Apple Intelligence map-reduce now extracts structured decisions, commitments with owners/deadlines, blockers, and `[E#]` sources per chunk before reducing; embedded MLX adds hierarchical chunking for >60 min meetings and automatic 1-shot JSON repair; and local note budgets expand to 1,600 characters while prioritizing marked Decision/Action/Question notes and objectives.
- **✨ Proactive live Apuntador, calm signals & compact stage** — recording now uses a slim editorial header, promotes the live summary to its own **Summary** tab, adds one-click **Decision / Action / Question** note markers (`⌃⇧D/A/Q`), surfaces a calm single-slot signal strip for detected commitments, decisions, language switches, talk balance and calendar wrap-ups, adds one-click Apuntador activation, past-meeting memory and local Ollama/MLX answers, brings live translation and Apuntador cards into the floating HUD and menu bar, links passive call nudges to active calendar events with a **Mini-panel** start option, and renames the detail rail to **Notes & Chapters** with counts on every tab.
- **📋 Executive Brief, due-date chips & new templates** — summaries now open on a scannable Executive Brief (overview, decisions, and to-dos with owners and due dates at a glance), add built-in **Design / ADR**, **Client / Sales**, and **Weekly Sync** structures with automatic pre-detection, cite sources across blockers and open questions, and copy cleanly for Notion and Email.
- **🌐 Bilingual citations & speaker chips** — cross-language summaries keep their verified clickable `[E#]` sources via bilingual meeting alignment, every owned to-do displays its owner chip, and summary source chips name who spoke beside the timestamp.
- **⚡ Live summary refinement & safer long-call budgets** — concise model refinements now publish cleanly during active calls without stalling on outages or deleted notes, Ollama fits safely inside its default 4k context window without leaking unfinished reasoning, and cloud BYOK keeps longer meeting notes.
- **🗂️ The selected meeting stays a light card** — clicking a meeting in the sidebar no longer paints it in your system accent colour, and a voice that holds 100% of a meeting or a live call shows its full share instead of "100…".
- **🎙️ See what you're recording with** — the recording footer names your microphone, confirms call-safe capture and shows the language Portavoz hears, and resizing the window mid-call no longer resets the Apuntador panel or the note you're typing.
- **🎧 Heard means heard** — a meeting only counts as heard when you listened through to the end with everyone playing; Only a voice skips the long silences inside its turns, and reloading the audio keeps the player where you left it.
- **✍️ Your edits reach the whole meeting** — fix who said a line, or merge and reword two lines, and the Voices table, Meeting health, voice strips, Today's brief quotes and Ask now read the meeting exactly as you corrected it.

## November 28, 2026

- **👤 The right owner on every to-do** — a commitment you hand to someone who wasn't in the meeting now names them on its card, and a suggestion only names an owner when that voice is someone you've confirmed, the same one the Confirm sheet picks.
- **🎯 Scrub and see the line** — clicking or dragging the player's strip, or skipping 15 seconds, now brings that moment's transcript line into view even while paused, the Voices table's turns line up with the player's strip, and long meetings stay smoother while they play.
- **📐 Summary menus stay in their gutter** — with copy, claim review and regenerate all on offer, Structure moves above the icons instead of running into the sidebar.
- **🧾 One look for every status** — done, needs attention and failed now look the same in Settings, Radar, the meeting page and the recording HUD, cards sit on the same paper everywhere, and the first-run setup sheet fits each step without an empty gap.
- **⌨️ Back and forward from anywhere** — ⌘[ and ⌘] (also in the View menu) step back and forward between Today, Ask, Insights, Radar and your meetings, and the arrow keys move between tabs like Week, Month and Year once a tab row has keyboard focus.
- **🔗 Last time follows the calendar event** — a meeting you record from your calendar stays linked to its event, so Today's brief finds what was said last time even after you rename the recording or the event, and once you've recorded a series from your calendar it no longer borrows the brief of another meeting with the same name.
- **🎨 Today keeps its colours and its brief current** — the next meeting's invitees keep their colours once you start recording it, a commitment or question you resolve elsewhere shows on Today's brief right away, and the sidebar keeps its air under the search field on every macOS version.
- **📐 Apuntador fits a small screen** — on a 1024 x 768 display the recording keeps your latest caption, who is speaking now and a readable Apuntador list, instead of squeezing the list under a question asked of you.
- **📞 One-click "Record call?" nudge** — Portavoz notices when a call starts in Zoom, Teams, Slack, Discord, Webex, FaceTime, or a browser (even without a calendar event) and offers a calm one-click banner to start recording, with a toggle in Settings › General; it and the calendar banner keep working with the main window closed and never stack.
- **📅 Commitments by due date** — Radar's To review opens on columns from Overdue through Today, the next days and next week: confirmed work as solid chips, suggestions you put off as dashed ones on the day they come back; click a chip to open it.
- **✅ Confirm right from Radar** — each suggestion in To review says who said it, who Portavoz thinks owns it and which meeting it came from, with its moments marked on that meeting's voice strip; Confirm, Review in meeting, Later or Dismiss without leaving Radar.

## November 27, 2026

- **🗣️ See who said it** — an Ask answer now reads like a page: your question as the title, the answer with numbered marks, and under it who said each quote, when, and where on that meeting's strip, with Play moment; follow-up questions wait above the composer, and an open commitment or a Markdown copy is one click away.
- **🔧 Reliable long summaries, imports, playback and sync** — Ollama chunks long transcripts and waits longer instead of overflowing its context; Skip silence plus Only my voice jump in one hop, and the player says when it can't play a file; imports are dated by when the recording happened and skip empty summaries; Settings calls out iCloud transcript-edit conflicts without a retry that can't fix them.
- **📍 Your meeting in the menu bar** — while you record, the menu bar shows the elapsed time and its panel opens on the live meeting: the clock, a strip of who spoke when and "You speaking · then S1, S2"; the floating mini panel names who is speaking too and adds a Note button, and Recent rows carry their own voice strips.
- **🧭 A calm live stage** — while you record, a strip shows who spoke when up to a red "now" edge, with your notes and the questions asked of you marked on it; captions fade as they age under the line being said, and Apuntador, Objectives and Notes sit beside the voices with a note field that always shows the time it will stamp.
- **🛡️ Resilient capture and lighter Refine on long meetings** — microphone and app-audio recovery now bound retries instead of stalling silently, per-app capture never widens to all Mac audio when a meeting app restarts, long recordings use far less memory during Refine and speaker diarization, shared models stay locked while in use, and long user notes no longer overflow Apple Intelligence summaries.
- **🎙️ Recording as a live stage** — a big clock beside the meeting's title and how many voices so far, then who is speaking now on top and who spoke last with "12 s ago" and their share; past six voices the rest fold into Others, and the sidebar's Return to recording shows the time.
- **🎚️ A player you can read** — the bar along the bottom of a meeting is now its voice strip, with chapter titles over their ticks and a readout of who is speaking in which chapter; Skip silence, Only my voice and Reduce echo sit beside the speed as one-click toggles.
- **🗂️ Marginalia, Apuntador and People** — the meeting margin now has three tabs: your notes become cards beside the line playing when you wrote them, a voice Portavoz named by itself waits beside that voice's first line to keep or undo, and suggested names and "remember this person" offers gather under People.

## November 26, 2026

- **⚡ Instant launch and faster search** — Portavoz opens your library without freezing the window, lets other tools read it while a meeting finishes saving, and finds meetings by meaning much faster in large libraries.
- **🗒️ Notes in the margin** — each decision and commitment now sits beside the transcript line that produced it, with who asked, who owns it and when it is due; confirm it or tick it off right there, and on a narrow window it folds under the line.
- **⚙️ Streamlined Settings in 5 categories** — Settings consolidates into General, Audio & transcription, Intelligence, Automations, and Data & privacy with cleaner sidebar navigation, moves Whisper and Vocabulary under Audio & transcription and Talk-time mirror under General, replaces internal jargon (`grep`, catalog RAM guidance, leases/scopes) with plain language, and removes the duplicate "Connect your calendar" button from the main sidebar.
- **🧭 Cleaner Meeting Detail, Radar, and Ask** — Meeting Detail shows speaker questions and interruptions right inside the Voices header (collapsing solo recordings to one line), keeps Chapters and Apuntador labeled in the side rail, surfaces a dedicated Structure menu beside the summary, and unifies pending commitments inside the To-dos tab; Commitment Radar shows live counts on Confirmed and To review while moving Review quality out of the main tabs; Ask replaces stacked segmented bars with inline source pills and loads person commitments in one click.
- **🎙️ Calmer, minimal recording screen** — live recording opens straight to Notes & Objectives in at most three tabs (Notes, Apuntador, and Summary), keeps one Apuntador control in the assist header, stops the top toolbar from shifting when proactive help turns on, and labels live speakers consistently as "You" and "Others".
- **♿ Full VoiceOver & keyboard navigation** — every icon-only control now has a localized accessibility label, the playback waveform supports VoiceOver scrubbing, `⌘1`–`⌘4` jump between Today, Ask, Insights and Radar and `⌘F` focuses library search, even with the sidebar hidden, and copying selected text in Command Palette (`⌘C`) works normally while `⇧⌘C` copies the cited Markdown answer.
- **📊 Interactive Insights dashboard** — clicking the Commitments tile opens Radar directly, heatmap cells reveal exact dates and meeting counts on hover, click or VoiceOver, and the rhythm/participation layout adapts cleanly to narrower windows.
- **🔒 Tighter local file privacy** — your library, recordings, compressed and imported audio, and post-meeting Shortcut handoff files are owner-only (`0600`/`0700`), failed Shortcut launches clean up their temp file immediately, and BYOK provider errors name the cause (like `model_not_found`) without echoing summary or transcript text.
- **🔐 HTTPS for external models** — remote BYOK endpoints, in Settings and `portavoz-cli --byok`, must use HTTPS; Settings says so right under the endpoint instead of silently greying out the switch, and Ollama or LM Studio on this Mac still work over `http://localhost`.
- **🇪🇸 Clearer Spanish privacy copy** — support diagnostics now say "anonimizado" instead of the false friend "redactado", Spanglish in Spanish notices ("transcript"/"refine") is translated cleanly, and Settings help copy in Audio and Automations matches the controls on screen.

## November 22, 2026

- **🧭 Back, forward and where you came from** — a meeting's title bar now shows "Today › Meeting name" with back and forward arrows (⌘[ and ⌘]), its title drops the date and time the kicker already gives, and the selected meeting in the sidebar is a light card instead of an accent fill.
- **📚 Both weeks in the sidebar** — "This week" now shows above your newest meetings at launch instead of hiding under the search field, and rows get more room to breathe.
- **⏳ The brief beside the countdown in a standard window** — from about a 1,000 pt window the countdown steps down a size so what each person said last time stays beside it, and your to-dos start higher on the page.
- **🪟 Today lives in the title bar** — the day, Ask and your automations now sit level with the window buttons instead of under an extra "Portavoz" row, so the countdown starts higher; in a narrow window Ask folds into its glyph and opens the full field.
- **🏷️ Every meeting named on Today's timeline** — a meeting that just ended keeps its title and minutes beside the Now marker, back-to-back meetings no longer run together, and tight titles shorten to a word instead of vanishing.
- **🎨 One colour per person on Today** — each person now keeps the same colour in the next meeting, the brief, your to-dos, Pick up and Who spoke today, and in dark mode the voices you have not heard yet stay easy to tell apart.
- **🌐 The website wears the new palette** — portavoz.app now uses the app's green-black night, its ink and the amber it shares with Secreteo, with each voice in the hero in its own colour.
- **🪶 The Portavoz mark on New recording** — the New recording button now leads with the three-strand mark, times like 02:18 read in one mono face across Today, summaries and Ask, and the "Dictation moved to Secreteo" notice is a compact card with Secreteo's mark.
- **🧘 Calmer with Reduce Motion** — with Reduce Motion on, the recording dot stays solid, the mic meter follows your voice without easing, the idle onboarding bars stop rippling, live captions stop shrinking and blurring, and Ask jumps to the newest answer instead of gliding.
- **🔎 Easier-to-read secondary text** — dates, hints, section headers and footnotes across the app use a darker ink that stays readable on paper, and switches keep a visible knob in dark mode.
- **🧾 A summary that fits any window** — reviewing the summary lives in a menu beside copy and regenerate, suggestions sit under the summary instead of on its rule, chapter titles show in full, and each voice's turns run the full width of its row.
- **🎧 A player that stays out of the way** — the meeting player now docks along the bottom of the whole page with its controls on one line at any window size and the time in plain ink instead of a red pill.
- **📜 One page per meeting** — summary, commitments, notes and transcript scroll as one page with nothing cut off in a small box, and a wide window keeps People, Apuntador and Chapters in a margin beside the text.

## November 21, 2026

- **📖 Transcripts with chapters** — the transcript now breaks into chapters with their time and title right in the text, each turn shows who spoke and when in the margin (click the name to rename them), and the line playing now is outlined instead of everything else fading.
- **📰 Meetings read like a document** — each meeting opens with its date, length and language above a serif title, the summary as a lede with its decision and to-do counts beside it, and the transcript right below; automations, Re-transcribe, Share and More (rename, trim, compress, delete) now live in the toolbar.
- **🎚️ Voices table** — under each meeting's title, every voice gets a row with its share, talk time and its turns on its own strip: click a name to jump to their next turn, press Only to hear just them, and an unnamed voice that sounds like someone you know offers the name right there. Big meetings keep you and five voices in colour and fold the rest into Others.
- **📌 Your to-dos say who said them** — on Today each open to-do now tells you who said it ("You said it", "Marta asked"), in which meeting and when, with the owner and due day on a chip; click it to land on that moment. Below, the meetings to pick back up show where you stopped listening on their voice strip, which ones you never played, their open to-dos and who spoke; the sidebar now lists just your past meetings, and Radar shows how many suggestions wait for review.
- **🎛️ Player menus in narrow windows** — when the meeting column is tight, speed, voice and playback options drop to a second row instead of hiding under the side panel.
- **⏯️ Pick up where you left off** — reopen a meeting and the player is back where you stopped listening; following a quote or search result still jumps straight to that moment.
- **🗓️ Who spoke today** — Today now adds up how long you and each person talked across today's meetings, then lays the day out on an hour ruler: every recorded meeting as its voice strip at its real time and length, the meetings still ahead as outlined pills with who's invited, and a red line at now. Click a meeting to open it, or an upcoming one for its brief.
- **🗣️ What they said last time** — beside the countdown, Today shows what each person said the last time this meeting met: a quote, a promise or a question still open, with who talked how much; click a line to jump to that moment, or the card to open the full brief. Meetings you record from the calendar now find last week's recording too.
- **⏳ Count down to your next call** — Today opens on your next meeting: a big countdown that turns to "Now" when it starts, who's invited in their voice colours, the call app, length and how often it repeats, with Record (⌘R) and Open brief right under it; the Ask field and any automations waiting for review sit in the header.
- **⏱️ See who spoke when** — under every meeting in the sidebar and in Today's recent meetings, a flat strip now follows the meeting from start to end in the colour of whoever was talking, with silence left blank, and it follows speaker fixes you make in the transcript.
- **🎨 Six colours at a time** — big meetings stay readable: you and the five people who talk most keep their colour, everyone else turns grey under "Others · n", which opens to the full list, and unnamed voices stay grey until you name them.
- **🧩 One family of controls** — buttons, voice chips, suggestions, tabs, checkboxes and cards share one shape with Secreteo: ink buttons, a red Stop, capsule chips with each voice's dot, a red "Now" on the player and Portavoz's own text on a green tint.
- **🧵 A new face: three voices** — the app icon is now three voice strands with your amber one swelling, in a light and a dark version that follow your Mac; the same mark sits in the menu bar and its middle swell turns red while you record.

## November 20, 2026

- **🇪🇸 Correct Spanish to-do badge** — Today no longer reads "1 abiertos" next to a meeting with one open to-do.
- **🔤 Titles in a serif of their own** — page and meeting titles, section heads and the recording clock are set in Fraunces, a soft serif that ships inside the app, while text and controls stay in SF.
- **🖋️ Ink on paper** — Portavoz trades indigo and violet for warm paper and ink in light and dark, so colour means something again: amber is you, each voice has its hue, red is only the live moment and green is what Portavoz wrote.

## November 13, 2026

- **🪶 Recording takes less of your Mac** — the recording window no longer redoes its layout many times a second for the mic meter, the clock and each new caption.
- **🎙️ Dictation moved to Secreteo** — global dictation is now its own app; your old dictation history stays on this Mac until its retention period ends, or until you delete it in Settings › Your data.

## November 8, 2026

- **🔒 Keep speech models ready** — shared Parakeet models stay on disk while a meeting, dictation or command-line transcription still uses them.

## November 5, 2026

- **🪶 Lighter model checks** — verifying a downloaded model no longer loads the whole file into memory.
- **🪶 Refine stays light on long recordings** — checking a long audio file before Refine no longer holds the whole file in memory.
- **📦 A lighter download** — Portavoz now ships without its debug symbols, so downloads and updates are smaller.

## November 4, 2026

- **📦 Download a model once** — models now live in one folder every build and app on your Mac can share, and yours move there without downloading again
- **🧩 See who shares your models** — Settings lists the models on this Mac, how much room each takes and which other apps use them
- **📝 What changed, before you update** — the update window now shows the notes for the new version
- **🤝 One dictation app at a time** — if another app handles dictation on your Mac, Portavoz says so in Settings and the menu bar, never pastes twice, and lets you switch back with one click.

## November 2, 2026

- **💬 Short answers stay in** — a quiet “Sí”, “OK” or “De acuerdo” into your microphone stays in the transcript instead of being dropped as noise.
- **🧠 Thinking models answer cleanly** — Ollama and cloud models that reason before answering no longer break your summary or leak their reasoning into summaries, Ask answers or Apuntador cards, and say so plainly when they run out of room before answering.
- **🔒 Recording notifications stay with their call** — a withdrawn call-ended question stays dismissed, and an old notification cannot stop a newer recording.
- **🍺 Clean Homebrew installs** — installing or upgrading Portavoz with Homebrew no longer prints a deprecation warning.

## October 31, 2026

- **❓ Questions keep their question mark** — the other side's sentences keep their closing “?” and “.”, and the stray rows holding only a dot are gone, in old meetings too.
- **🎯 Parakeet Ultra is the dictation default** — your dictation uses the more accurate model as soon as you download it from Settings or onboarding; nothing downloads on its own.
- **🎙️ Names from voices you know** — when a remembered voice is an unmistakable match, the speaker is named as you open the meeting, marked "Marta · by voice", and one Undo clears it.

## October 30, 2026

- **🗣️ Voice suggestions you can trust** — speakers found after you open a meeting get suggested too, named speakers lose their chip, and two remembered voices that sound alike stay quiet instead of guessing.
- **📏 Summaries as short or as long as you need** — pick Concise, Standard or Detailed in Settings or from Regenerate → Detail, on whichever engine you use.
- **🏷️ Names follow you into the summary** — rename a speaker and the summary updates to the new name right away, no regeneration needed.
- **⏹️ Cancel translation** — stops after the current line so the next background job can continue.
- **🌍 Share a meeting in the other language** — after translating a transcript, pick its language under Export › Transcript language and the Markdown, PDF, subtitles or Gist go out translated.
- **🛑 Wait for background work** — removing a silent tail stops safely if another processing job starts while its audio copies are being prepared.
- **🛟 Keep a recovery copy** — removing a silent tail preserves the original audio backup if a disk error also prevents restoration.

## October 29, 2026

- **🧹 Refine stops inventing words in a quiet room** — faint room noise no longer turns into "Gracias." or Portuguese phrases, and every passage stays in English or Spanish.
- **✂️ Cut the silence after the call** — if a recording kept running long after everyone left, the player's ⋯ menu offers to remove that quiet tail from the audio and the transcript, freeing the space and fixing the meeting's length.

- **🔚 Echo sorted right up to Stop** — the other side's voice your microphone picked up as the recording stops now goes to them too.
- **🎙️ Keep your final words** — microphone speech that extends past the measured speaker echo stays yours, even when the other audio channel ends early.
- **👆 Click the words to jump there** — in a meeting with audio, clicking anywhere on a transcript line now plays from that moment, not only its time.

- **⏩ A player that skips the dead air** — long silences shrink to a small labeled mark on the waveform and playback jumps over them; skip 15 seconds, change speed, and play just one person's turns from the new compact player.

- **⏹️ Forgot to press Stop?** — when both sides go quiet for three minutes after a call, Portavoz asks whether the call ended (also as a notification) and stops by itself five minutes later unless you keep recording.
- **🤫 Refine skips the silence** — Refine now transcribes only the moments people actually speak: no more "Thank you." every 20 seconds or Japanese and Russian phrases in quiet stretches, English stays English, and long meetings with little talk refine much faster.

## October 28, 2026

- **🔈 Speakers no longer put words in your mouth** — when you take a call on speakers, what the others say no longer shows up as yours; Portavoz measures the speaker echo after the call, removes the duplicates and gives anything only your mic caught back to the person who said it.

## October 27, 2026

- **🍎 Clearer Apple Intelligence notices** — summaries, Apuntador and Settings explain when Apple Intelligence is off instead of pointing at older macOS versions.

## October 26, 2026

- **🔄 Imports that never stall** — a new import or meeting that arrives while the library is briefly busy starts processing seconds later on its own.
- **⌨️ Keyboard-friendly screenshots** — on the website, an enlarged screenshot takes keyboard focus, keeps the page behind it out of reach, and returns you to the same thumbnail when it closes.
- **🌍 Read a meeting in the other language** — choose Translate in a meeting's transcript to read it in English or Spanish, translated on your Mac; lines already in that language stay as they are, and Original is one click away.

## October 25, 2026

- **🔠 Capitals that fit the sentence** — turn on “Match capitalization to the text before the cursor” and dictating mid-sentence continues in lowercase while a new sentence starts with a capital; names, acronyms and your own spellings keep theirs.
- **📚 It learns your words** — after you fix a word by voice, press “Always write” and Portavoz spells it your way from then on; Settings groups every way a word is heard under its spelling.
- **🌐 Dictate in one language, paste in the other** — set “Translate dictation into” to English or Spanish, for every app, one app or just this dictation: Portavoz translates on your Mac with Apple's languages, and Paste original is one click away.
- **✏️ Fix it by voice** — turn on spoken corrections and start your next dictation with “change Friday to Monday”, “delete Friday” or “scratch that”: Portavoz fixes only what it just pasted, while it is unchanged, instead of typing the command.
- **🗣️ Say how to rewrite it** — while rewriting a selection, press Say how or your dictation shortcut and just say what you want ("shorter, with a greeting"); Portavoz rewrites it that way, previews it and still keeps every fact.
- **🪄 Rewrite any selection** — select text in any app, choose Polish or a recipe from the menu bar or with ⌃⌥⌘R, check the preview and press Return to replace it; facts, names and numbers stay as you wrote them.
- **🧑‍🍳 Polish recipes** — tell Polish how to shape what you dictate: Formal, Friendly, Bullet list, Concise or your own recipe, as the default, per app or for one dictation, and it still never changes a fact, name or number.
- **✨ Polish your dictation** — a new Polish text mode fixes grammar, punctuation and false starts with your summary engine on this Mac before pasting, never changes a fact, name or number, and you can always paste the version without polish.

## October 24, 2026

- **🌎 Spanish all the way** — the last labels that still showed in English with Portavoz in Spanish, such as "Saving…" when you stop a recording, are now translated.
- **🍏 Made for macOS 26 Tahoe** — the next Portavoz requires macOS 26; Macs on Sequoia or earlier keep 1.2.0, and updates and Homebrew won't offer them a version they can't open.

## October 23, 2026

- **📊 See how much you dictate** — turn on dictation statistics to see dictations, words, speaking time and an estimate of the typing you saved over the last week or month, plus the apps you dictate into most; only counts are kept, never what you said.
- **⌨️ Dictate from Shortcuts** — new Shortcuts actions start or finish dictation, paste your last dictation, search your saved dictations or open them in Portavoz; dictating from a Shortcut keeps your app in front.
- **🔌 Connect your AI tools in one click** — Portavoz now includes its command-line tool and MCP server: install it from Settings › Integrations (or get it with Homebrew) and copy the ready-made command for Claude Code or any MCP client.

## October 22, 2026

- **🌎 Ask about dictations in either language** — ask in English about something you dictated in Spanish, or the other way around; Portavoz rewrites your question with the on-device model and stores nothing about your dictations.

## October 21, 2026

- **💬 Ask about your dictations** — pick Dictations in Ask to ask what you dictated, or just "today's dictations" or "what I wrote in Slack this week", with each answer citing the app and time; it works only while your history is on, and a citation opens that dictation.
- **📎 Add a dictation to a meeting's notes** — from Dictations, send what you said to any finished meeting; it lands next to the moment you dictated it and travels with that meeting's notes.
- **🤖 Let your AI tools read your dictations** — turn on "Let agents read the history" and local agents connected to Portavoz's MCP server can list, search and read what you dictated; off by default, and checked on every request.
- **🔎 Search your dictations** — type a few letters in Dictations to find what you said, even without the accents, and narrow it to one app or to text that didn't reach its app.

## October 20, 2026

- **🗂️ A private dictation history, if you want one** — turn it on to find what you dictated in the new Dictations page, including text that never reached its app; it stays on this Mac for 7, 30 or 90 days, and you can delete one or all.
- **🎙️ Try dictation before you rely on it** — setup now has a dictation step: turn it on, check the shortcut and Accessibility, and dictate into a practice field with your real microphone; the same field lives in Settings › Audio & dictation.
- **🔒 Paste last forgets when your Mac sleeps** — text that wasn't sent can no longer be pasted after your Mac sleeps or locks; the notice still lets you copy it.

## October 19, 2026

- **📍 Dictation opens where you type** — the strip appears right under your text cursor (or beside the pointer when an app hides it), and you can drag it away while you speak.
- **🫥 "Not verified" notices step aside** — after pasting into apps like Zed, the notice closes by itself after a few seconds, or right away with its × or Escape; Paste last still has your words.
- **🤏 A tiny dictation indicator** — turn on "Show only a small indicator" to see just a floating sound wave and the time while you dictate, without the live text.
- **🌊 A sound wave that follows your voice** — the dictation strip now shows moving sine waves instead of a level bar.
- **⌛ See when the speech model is still loading** — the dictation strip shows an hourglass and "Loading speech model…" until words can appear, so you know to keep talking.
- **📋 Paste last rescues text that wasn't sent** — if a dictation couldn't land because you switched apps, click into the new field and choose Paste last (or ⌃⌥⌘V) to drop it there.
- **⏳ Pauses count only once the model is ready** — "Stop after a pause" no longer ends a dictation while the speech model is still loading.

## October 18, 2026

- **🌐 Fn shortcuts never end your dictation** — holding Fn for a shortcut while you dictate no longer stops a dictation you started with a tap or the hotkey.
- **⏹️ Cancel the Parakeet Ultra download** — changed your mind about the 613 MB download? Cancel it from Settings, or switch back to Parakeet.

## October 17, 2026

- **🙏 Credits for the models on your Mac** — Settings → Your data now names who made each speech and language model, its license, and where it comes from.
- **⏸️ Dictation that stops when you do** — turn on "Stop after a pause" and a tap-started dictation pastes on its own after 1.5–3 seconds of quiet.
- **↩️ Paste your last dictation again** — dictated into the wrong field? Pick "Paste last" in the menu bar (or turn on ⌃⌥⌘V) within 15 minutes; it lives only in memory and is gone when your Mac sleeps.
- **🌐 Hold Fn to dictate** — hold Fn, Right Option or Right Command while you speak and let go to paste; shortcuts with those keys keep working.
- **🎯 Parakeet Ultra for dictation** — pick a more accurate dictation model in Settings (a 613 MB download), with a third fewer word errors and much better mixed English and Spanish; meetings keep using Parakeet.
- **↩️ Say "new line" to break lines** — in Clean mode, "new line" / "nueva línea" starts a new line and "new paragraph" / "nuevo párrafo" a new paragraph, without stray commas.
- **🩹 Soft contractions no longer stop dictation** — a quietly spoken word like "it's" can no longer end a dictation with an error halfway through.

## October 16, 2026

- **🤫 Silence no longer gets pasted** — dictations with no speech are now held back by default and offered to copy, with a tiny 1 MB voice detector that downloads when you turn on dictation (already dictating? tap Download in Settings → Audio).
- **⏱️ Quick phrases aren't mistaken for taps** — a brief hiccup while the microphone opens no longer makes a short dictation look like an accidental key press and throw it away.
- **🤫 Silence stays out of your text** — turn on "Skip dictations without speech" and a tiny on-device voice detector keeps silence and background noise from being pasted; the text is still there to copy if it got it wrong.

## October 15, 2026

- **🎙️ Dictation hears your first word** — the microphone starts the moment you press the shortcut, even while the speech model is still loading, so nothing you say is lost and letting go of push-to-talk early no longer cancels.

- **🔔 Optional dictation sounds** — turn on a short sound when you start dictating and another when the microphone closes.

- **⚡ Dictation ready at launch** — optionally load the dictation model when Portavoz opens so the first dictation starts faster; it still unloads when idle.

- **✨ Smoother dictation** — dictated words join your text with the right spacing, Esc cancels while you speak, the strip keeps your newest words in view, and a quick second press can no longer interrupt an insertion.

- **⚡ Lighter chapter preparation** — reuses corrected rows instead of rebuilding the transcript for each review update.

- **⚡ Smoother meeting review** — keeps transcript corrections ready while summaries, notes and playback update.

- **📂 Quicker audio import** — opens the native file chooser without holding up the menu, and lets you cancel and try again safely.

## October 14, 2026

- **🗣️ Steadier live text** — keeps opening words and deliberate repetitions while replacing unfinished words cleanly in dictation and meeting captions.

## October 13, 2026

- **💾 Clear disk-space recovery** — model setup now tells you when a download needs more disk space.

- **🎯 Ready-to-play citations** — jump to a cited moment as soon as its audio is ready while optional compression checks finish.

- **🎧 Keep imported audio within reach** — replay, refine and share imported MP3, AAC, AIFF and M4B recordings; retry copies stay protected until importing finishes, already-compressed audio is never re-encoded, and import only offers formats Portavoz can play.

- **🔄 Processing recovery** — meetings no longer stay stuck when a retry becomes ready or an interrupted worker's wait ends.

## October 9, 2026

- **🛡️ Safer recording moves** — protects conflicting audio copies and restores moved recordings if the new folder setting cannot be saved.

- **🔄 Keep your review choices** — syncing a meeting update preserves action items you dismissed or deferred on this Mac.

## October 8, 2026

- **📋 Safer dictation paste** — keeps every clipboard item and format, protects newer copies, and keeps your text ready to copy when the clipboard can't be borrowed safely.

- **🌐 Reliable website controls** — language and screenshots keep working when browser storage is blocked, and copy feedback confirms success only after the clipboard accepts the install command.

- **🔄 Clear model setup recovery** — see a safe explanation when model preparation fails, retry, or continue setup without models.

- **📦 Easier first install** — the website leads with the DMG and states the published release's macOS requirements beside the download.

- **📥 Audio import queue** — import several files at once, follow each one’s progress in your language, cancel or retry without touching your originals, and keep the transcript even when speaker identification is unavailable.

## October 7, 2026

- **🔑 Safer credential updates** — a failed API-key replacement keeps your previous working credential.

- **🎛️ Dictation your way** — choose Literal or Clean, save a mode for each application, and override it for one session without changing your defaults.

- **📨 Honest dictation delivery** — distinguish verified insertion from an unconfirmed send; keep unconfirmed text available to copy or discard without automatically pasting twice.

## October 5, 2026

- **🛡️ Safer dictation recovery** — scroll and select the full recovered text, and Copy works whatever your clipboard held; apps that hide their text field keep pasting as before.

## October 2, 2026

- **📝 Dictation recovery** — keep text when its original field changes; copy, explicitly reinsert, or discard without losing it to another trigger.

## October 1, 2026

- **🎙️ Reliable dictation handoff** — Stop finishes microphone cleanup before typing, and late captions or feedback cannot interrupt your next dictation.

- **🛡️ Dictation stops before a broken paste** — interrupted or overloaded audio now shows a clear failure instead of automatically inserting an incomplete result.

## September 30, 2026

- **📐 A steady meeting page in small windows** — the page picks its layout as soon as it opens, instead of jumping to the transcript when the audio finishes loading.

- **🪶 Lighter model memory** — release idle models sooner without interrupting work or changing your model choices, with clearer RAM guidance.

## September 29, 2026

- **📖 Meeting details fit compact windows** — switch between the full transcript and meeting notes without losing the playback controls or transcript corrections.

## September 28, 2026

- **🎙️ Dictation gets breathing room** — background maintenance waits while dictation prepares, captures and finishes, even when a meeting ends at the same time.
- **🎙️ Dictation that waits for your microphone** — clear preparation and recovery messages, your preferred input, and no accidental delivery while audio is still getting ready.

## September 27, 2026

- **🎙️ Your choice of live speech engine** — keep multilingual Parakeet or explicitly prepare Apple Speech for English or Spanish on Tahoe, with provisional words kept out of saved meeting facts and pasted dictation.

- **🎙️ Cancelled starts stay quiet** — dictation that is already cancelled when preparation begins no longer starts a speech-model load.

## September 25, 2026

- **⚡ Smoother dictation text** — live updates stay lightweight as your text grows, without bringing back cancelled words.

## September 24, 2026

- **🌐 Clearer dictation language hints** — your dictation language now reaches the live decoder, with a plain note on why Spanish and English can still mix.

## September 22, 2026

- **🎙️ Sharper live captions and dictation** — a reviewed speech-engine update keeps more bilingual phrases intact in meeting captions and dictation, without changing your models, privacy settings or workflow.

## September 16, 2026

- **⚡ Automations, at a glance** — every automation shows its switch and when it last ran; the list of things "coming later" is gone.

- **👋 Setup shows what happens during a meeting** — a new onboarding step introduces Apuntador, Radar and Automations in one line each, with an example card and the Apuntador switch right there.

- **🔎 Ask, Radar and the library, tidier** — Ask puts the question box above the answers and lists every source on one line; Radar shows reminders as a chip and keeps each commitment's history behind one click; Import moved into the record button's menu and meeting rows no longer start with a date.

- **🌅 Today leads with your next meeting** — the next call is the hero with its countdown, brief and record button; Ask is a field you can type in with three ready questions; to-dos and recent meetings sit side by side. The week's numbers moved to Insights.

- **🗨️ Apuntador always says what it's doing** — a chip beside the assist tabs reads Listening, Questions only, Off or Unavailable, with the one action that changes it. Translated lines show a small mark instead of repeating the language on every line.

- **📣 One line of status while you record** — instead of a stack of banners, the recording shows the one thing that matters now with its action; anything else waits behind "N more".

- **🎛️ A calmer recording bar** — Translate, Apuntador and Catch me up stay in view; Proactive, Interview, Suggest a question and the mini panel wait in a More menu that shows what is on.

- **⚙️ Settings, seven panes and a window you can resize** — voice and Apuntador now live with Intelligence, sync and background activity with Your data. Each control keeps one short line; the long version opens from "How it works". Apuntador shows one status: ready, questions only, or unavailable.

- **🗂️ Three lenses beside the transcript** — People, Apuntador and Chapters now share one always-present side column; pick the lens you need instead of scrolling past the others. Privacy and action history moved to a small chip under the title that opens on click.

- **📐 The meeting page fits your screen** — the summary, commitments and notes take only the space they need, so the transcript gets the rest of the window instead of a fixed box. Long material still scrolls in place, and the player stays put at the bottom.

- **🚦 Warnings look different from errors** — an orange circle means "still working, keep an eye on it"; a red triangle means "stopped". Recording banners, the error screen and Today use the same code, buttons carry an icon, and tooltips start with what the control does.

- **🎯 One icon per idea** — Today, Radar, Apuntador, Automations, privacy, retry and history each keep one icon across the whole app, and the ✦ spark now only marks text Portavoz generated.

- **🔒 One privacy line, not five** — the sidebar chip "On your Mac" is now the only privacy reminder in the window; click it for the short version and a link to your activity log. Today, Insights, the menu bar, onboarding and Settings stop repeating it.

- **🧹 Plainer words everywhere** — Portavoz stops talking like its own source code: "sources" instead of "evidence", "activity" instead of "receipts", one short privacy line instead of three, and tooltips you can read in one glance. The in-meeting assistant is Apuntador in both languages, and Suggested actions are now Automations.

## 1.0.1 — September 15, 2026

**Recording starts on every Mac.**

- **🎙️ Recording starts on every Mac** — a fresh install no longer quits when you press record: the app now reads its bundled Apuntador question model from inside the app, instead of depending on the machine that built the release.

## 1.0.0 — September 11, 2026

**Today's agenda, yesterday's answers.**

- **Your day starts on Today** — the agenda with a countdown, a brief and an event-linked recording per meeting, the open to-dos, the meetings to resume, and one-click questions for Ask.
- **Ask answers with evidence, from the sources you choose** — exact search first, local semantic recall when you enable it, the public page you point at, the local engine you pick, and answers that stream while they are written and stop at their deadline.
- **Commitment Radar and confirmed decisions** — promises stay in view, know when they are yours, wait for your confirmation, can become reminders, and file by topic in a meeting memory graph that rebuilds in seconds.
- **Portavoz proposes, you confirm** — Skills turn action items into GitHub or Linear issues, email recaps, secret Gists and reminders only after your review; every run leaves a receipt that reopens its source, and approvals really expire.
- **Apuntador while the room waits** — live answers, catch-up, suggested questions, objectives, interview help grounded in your own notes, and proactive help that is never autopilot, on every supported Mac.
- **Fix the transcript, keep the source** — split, merge and correct lines; search, Spotlight, semantic recall, summaries and Apuntador all learn the fix without touching the recording.
- **Recordings that survive the real world** — a mic or headphone switch, a busy disk, a transcription hiccup at Stop, a crash mid-processing, a broken library or a damaged audio file no longer cost you the meeting.
- **Native Mac workflows** — Siri and Shortcuts start and stop recordings and open exact work, Spotlight indexes your private work, your next meeting comes with a brief, and reminders heal themselves.
- **Lighter on long meetings** — AI tasks yield to live recording, semantic backfill and backups step aside, and captions, waveforms and meters stay smooth for hours.
- **Bilingual and accessible throughout** — Spanish everywhere in Meeting Detail, and individually addressable accessibility controls across the live panel, Companion cards, Skills and notes.

## 0.7.0 — July 28, 2026

**Live help, safer recordings.**

- **Recording that protects the call and the result** — call-safe capture avoids taking over voice processing, Stop preserves the strongest valid audio and transcript state, and recovery explains exactly what is safe.
- **Multilingual captions that remain the source of truth** — every actor keeps the language they spoke, live translation renders separately, and Refine becomes a reviewable draft instead of silently replacing the meeting.
- **Apuntador while the room is waiting** — live answers, catch-up, suggested questions, objectives, and talk balance help during the meeting without uploading it by default.
- **Private recall that reaches the right second** — accent-insensitive bilingual search, optional local semantic matches, Ask, Spotlight, MCP, and citations all converge on the same durable meeting evidence.
- **A clearer review loop** — reversible clear playback, dismissible suggestions, enhanced notes, recaps, subtitles, chapters, privacy receipts, and actionable processing recovery make finished meetings easier to trust and use.
- **Native Mac workflows** — Shortcuts, Spotlight, Siri, the menu bar, global dictation, mouse push-to-talk, calendar briefs, and meeting-end automations bring Portavoz into the rest of macOS.
- **Measured local performance** — scoped reads, bounded observation, background model preparation, and release benchmarks keep large libraries and active recordings responsive.

## September 12, 2026

- 🌐 **Settings in your chosen language** — importing a language updates navigation immediately without changing your current pane.

- 🧩 **Import only real changes** — equivalent vocabulary and dictation rules stay untouched, including settings saved on older macOS versions.

- 📦 **Preferences that travel safely** — export language, vocabulary and text settings, then review every change before importing; permissions and feature activation stay yours.

- **⌨️ Reliable dictation shortcuts** — recover unavailable shortcuts and keep on-screen help in sync with your chosen keys.
- **🩺 Clearer support diagnostics** — export a private snapshot of RAM, CPU time, thermal state and model residency without sharing meeting content.

## September 10, 2026

- **💾 Safer live notes and objectives** — accepted changes survive interrupted recordings, and failed saves keep your input available to retry.

- **📝 Keep unfinished live notes and objectives** — switching tabs or browsing the library no longer discards what you are typing.

- **♿ Clear live-note actions** — note entry, Add and Remove now have individually addressable accessibility controls.

- **🎯 New objectives stay in view** — when several arrive together, the panel reveals the latest one instead of leaving it below the fold.

- **♿ Dismiss catch-up with accessibility controls** — the recap keeps its close action individually reachable.

- **💡 Your latest request takes the spotlight** — switching between catch-up and a suggested question cancels the previous request instead of hiding the new one.

- **🔔 Only new Companion cards count as unread** — returning to the panel no longer marks the cards you are viewing as unseen.

- **♿ Companion actions stay attached to their cards** — dismissing another answer no longer changes which card an accessibility action targets.

- **🔇 Mute stays silent across audio buffers** — a sample from before mute can no longer leak into the next recorded buffer.

- **🎧 Seamless microphone profile changes** — sample-rate changes are handled even when macOS does not send a device-change notification.

- **🗃️ Upgrade without losing access to your library** — older saved skill preferences stay intact, even when their identifiers contain multibyte characters.

- **🎙️ A busy disk no longer ends your recording** — when writing falls behind, an audio packet that arrives a frame larger than expected is handled instead of stopping the capture mid-meeting.

- **🎧 Swapping headphones mid-meeting sounds clean** — the audio for the new device starts fresh instead of blending one sample of the old one across the gap.

- **📝 Your half-written note survives switching panels** — the draft stays put while you check a card or your objectives.

- **💡 "Suggest a question" always answers** — a card sitting in the focus slot no longer swallows it.

- **👀 The meeting's words never get squeezed off screen** — on a short window the captions and the assistant shrink together instead of one taking all the room.

## September 9, 2026

- **🎯 The live panel fits on screen again** — Apuntador shows one panel at a time instead of stacking eight, keeps the newest answers open and folds older ones to a single line you can reopen, and never lets one long answer swallow the panel.

- **🙋 A question aimed at you never gets buried** — when someone asks you by name, that card moves above everything else and stays there while you switch panels.

- **↕️ Give the assistant as much room as you want** — drag the divider between the captions and the panel. Making the window taller now grows both, not just the captions.

- **🎧 Switch your mic mid-meeting and stay in sync** — a replacement device running at a different sample rate no longer drifts a little further out with every second of audio.

- **⚡ Live captions stay smooth in long meetings** — speaker labels are resolved over just the turns that can match, and the caption list is only redrawn when something actually changed.

- **✍️ Fixing the transcript is fast on long meetings** — a batch of corrections reads the meeting once instead of once per edit.

## September 8, 2026

- **🎙️ Every meeting keeps the work it was promised** — if a voice is enrolled while a meeting is still processing, its speaker separation is redone instead of quietly skipped, and a recording whose live captions failed is never presented as complete when only part of it was captured.

- **☁️ Switching iCloud accounts no longer wedges sync** — unsent changes survive the switch and keep syncing to the new account.

- **🔔 An honest Reminders prompt** — the permission text now says the reminder is saved to the Reminders list you choose and may sync through that account, instead of promising it never leaves your Mac.

- **🗑️ Emptying the trash always works** — permanently deleting a meeting whose transcript you corrected more than once no longer fails partway; the meeting and its correction history go together.

- **🗓️ Today, at a glance** — Portavoz now opens on your day: the agenda with a brief and a linked recording per event, the to-dos still open, the meetings to pick back up, and one-click questions for Ask. Nothing to scroll, nothing to type.

- **🌐 Spanish everywhere in Meeting Detail** — segment and minute counts, the alternate summary engine menu, the preparing state, and title-template hints now follow your app language.

- **🔇 Silence detection keeps incomplete files** — an imported file that ends early is never mistaken for a silent channel and dropped.

- **🧩 Suggested actions stay consistent** — a skill switched off with a multibyte name is stored exactly as the Skill domain expects, and a standing pre-meeting brief retires the one-shot offer for the same event.

- **☁️ Sync and backups report honestly** — the private-sync journal keeps watching after a stream ends, and a cancelled sync or backup is reported as cancelled instead of as a failure.

- **✏️ Edit after restoring** — a transcript line whose split, merge or hide was undone accepts text and speaker corrections again.

## September 6, 2026

- **🎙️ Background recording stays intentional** — Recording and saving now explicitly remain user-requested work when the meeting window is out of view, without overriding your Mac's sleep settings.

- **✨ A calmer workspace** — Clearer navigation, useful first actions, native selection, and accurate local-AI guidance make your meeting workspace easier to use.

## September 5, 2026

- **🎙️ Honest recording recovery** — Audio backlogs stay bounded, saved prefixes drain safely, and capture interruptions remain visible even after transcription succeeds.

- **⏱️ Answers respect their deadline** — Expired AI responses can no longer slip into Ask while a busy Mac is processing the timeout.

- **🎧 Accurate stereo capture** — Stereo input keeps the right channel balance, while malformed audio buffers fail safely instead of being mixed incorrectly.

- **🎙️ Safer recording failures** — Invalid audio timing or formats stop only the affected source, preserving accepted audio while the healthy channel continues.

- **🔎 Clearer reference searches** — Questions about one ticket or code keep a matching leading text result from being displaced by weak semantic overlap.
- **🛑 Automatic briefs respect recording pauses** — Late calendar work can no longer recreate a paused timer or replace the next scheduled preparation.
- **🌐 Live translation respects language changes** — Cancelled work can no longer replace the current language status or clear a newer download choice.

## September 4, 2026

- **🔎 Search setup keeps its progress** — Returning to Settings no longer lets an older availability check reopen preparation or replace its ready state.

## August 30, 2026

- **🧭 Citation jumps wait for playback** — Command-palette answers keep their exact meeting moment until the destination player is truly ready.

## August 29, 2026

- **🔄 Automatic briefs resume after rapid recording changes** — A delayed recording signal can no longer leave private pre-meeting preparation waiting until another calendar change.
- **🧱 Corrupt issue evidence fails safely** — An impossible meeting timestamp can no longer close Portavoz while you prepare a reviewed GitHub issue.
- **⚡ Cancelled automatic-action waits release immediately** — Leaving a request no longer keeps its Settings waiter alive, while the shared private brief can still finish safely in the background.
- **🛑 Automatic-action errors lock stale controls** — Even cancellation-shaped local failures now require one verified reload before another automatic-rule change can run.
- **🧭 Automatic actions never fake success** — A failed local reconciliation now stays queued and Settings asks you to reload instead of pretending the automatic brief was verified.
- **🤖 Automatic briefs stay under your control** — Create, pause, inspect, retry, and delete one private local pre-meeting rule, with every prepared brief and run status visible in Suggested actions.
- **🐙 Review-first GitHub issues** — Turn one cited pending action item into an exact issue only after reviewing its repository, title, body, and evidence.
- **✨ Live help survives missing models** — Keep useful rolling highlights on Sequoia or Tahoe while local AI refines them only when ready and live translation recovers without stale captions.
- **💬 Apuntador reaches every supported Mac** — Detect English and Spanish questions privately on Sequoia or Tahoe, with honest question-only cards whenever no answer engine is available.
- **⚙️ Background work stays visible** — Follow recovery, meeting processing, Spotlight, semantic search, and memory-graph activity from one private status center, with recording always taking priority.

## August 28, 2026

- **🎯 New objectives stay in view** — Add a live meeting or interview objective and Portavoz brings the accepted row into view automatically, even in a compact recording window.

## August 27, 2026

- **🛠️ Transcript fixes stay reachable** — Open text, speaker, split, merge, and hide corrections reliably even in a compact meeting window, without losing the immutable original evidence.
- **🎯 Interview objectives stay identifiable** — Newly added objectives remain readable and reachable by assistive technologies throughout the live interview flow.

## August 24, 2026

- **✨ Proactive help, never autopilot** — Opt in per recording for source-disclosed nudges about open objectives or measured talk balance, pause anytime, and know no model, Web request, or action runs behind the card.
- **📝 Ask remembers what you wrote** — Search only your explicit raw notes, get a locally generated answer with exact author, meeting, and time sources, and keep AI-enhanced notes out of the evidence.
- **🎙️ Interview answers stay grounded** — See the current question, set bounded objectives, and request a private answer backed by exact earlier captions—or get an honest abstention.
- **🌐 Ask reads the public page you choose** — Approve one direct web request, get a locally generated answer with clickable citations and freshness, and keep your question and meetings away from the page.
- **🔎 Ask searches exactly where you choose** — Keep a question inside your Library or one selected meeting, while Web stays visibly unavailable instead of silently searching somewhere else.

## August 23, 2026

- **💬 Ask uses the local engine you chose** — Get grounded manual answers from Apple Intelligence, Ollama, or the built-in MLX model, including on Sequoia, while exact passages remain available when generation cannot finish.
- **⚡ Ask answers arrive while they are written** — Replace a pending question immediately, read bounded local answer progress, and keep exact evidence when generation times out or is unavailable.
- **🧠 Built-in summaries keep room to finish** — Long meetings now reserve guided-generation headroom instead of failing at Apple Intelligence's context limit.
- **✨ Suggested actions explain themselves** — Settings now names suggested actions plainly in English and Spanish and makes clear that nothing runs before you review and confirm it.
- **♿ Proposed Skills stay distinguishable** — Repeated offers for the same Skill now have unique English and Spanish assistive-control names without revealing their meeting.
- **🔄 Proposed Skills stay current** — Refresh verified offers without reopening Settings or adding background polling.
- **🧹 Empty Skill history recovers in one click** — Clear Skill and time filters from a no-match activity view without losing its lifecycle scope.
- **📜 Skill history only promises what exists** — “Show more” now appears only when another matching run is really available, avoiding a pointless reload at exactly 20 results.
- **🕒 Skill history stays time-focused** — Limit activity to the past day, week, or month without loading unrelated runs.
- **🔎 One Skill, exact history** — Filter activity by an available Skill without losing lifecycle scope, bounded expansion, or truthful empty results.
- **🔄 Skill activity refreshes without losing your place** — Re-read the selected activity view on demand while keeping its current 20- or 50-run window.

## August 22, 2026

- **📜 Older Skill runs stay within reach** — Expand any activity view from the newest 20 receipts to a safe 50-run window only when you ask.
- **🔄 Skill controls recover in place** — If a control change cannot be verified, reload durable policy without closing Settings or repeating a change that may already have committed.
- **🧭 Skill receipt evidence survives unrelated policy trouble** — Historical source review and outside-outcome guidance stay available when execution policy cannot be read, while local recovery still waits for verified current controls.
- **📅 Changes since a meeting stay exact** — Choose one confirmed topic and one exact meeting in Ask to see every later confirmed decision replacement, with both sides and their original proof.
- **🛑 Active blockers reveal their proof** — Open one exact current commitment in Ask, see every confirmed decision blocking it, and jump to the evidence that established the blocker.
- **🔁 Decision changes keep both sides of the story** — Choose one exact confirmed topic in Ask, see which confirmed decision replaced which, and open the current evidence without losing the earlier source.

## August 21, 2026

- **🕰️ First topic memory opens its proof** — Choose one exact confirmed topic in Ask, see the first discussion you explicitly confirmed for it, and jump straight to the meeting moment that established it.
- **🧭 Confirmed decisions stay filed by topic** — Choose one exact confirmed topic in Ask and review its current source-backed decisions without identity guessing or Apple Intelligence, with every result linked to the meeting moment that proves it.
- **🧠 Confirmed commitments answer without guessing** — Choose one exact confirmed person in Ask and review their current source-backed commitments, even without Apple Intelligence, with every result linked to the meeting moment that proves it.
- **🧭 Skill receipts reopen their source** — Review a verified non-failed run in its exact meeting or commitment without running it again, even while Skills are paused; calendar receipts stay honestly in the menu bar.
- **🛡️ Unreadable voice data stays protected** — Portavoz no longer replaces encrypted voice identities when their key or file cannot be opened, and Settings keeps an explicit retry or reset available without claiming anything changed.

## August 20, 2026

- **🔎 Ask keeps tied evidence in a stable order** — Repeating the same local question now returns equally ranked meeting evidence in the same order, keeping citations predictable.

## August 13, 2026

- **🧭 Skill activity stays truthful while it refreshes** — Changing views or revoking approval hides old rows immediately, keeps independently verified controls available, and names empty results clearly.

## August 12, 2026

- **⌨️ Skill receipts return you to the exact row** — Close receipt details with Escape and continue from the same run with keyboard or assistive focus instead of losing your place.
- **♻️ Failed local Skills return to safe review** — Open a recoverable failed receipt back in its exact meeting or commitment without rerunning it; calendar recoveries stay in the menu bar, and uncertain external outcomes remain verification-only.
- **🧭 Review a proposed Skill where its proof lives** — Jump from Settings back to the exact meeting or commitment context without running anything, while calendar briefs stay honestly in the menu bar and a failed jump keeps the proposal available.
- **🛑 Revoke a waiting Skill before it starts** — Cancel one confirmed run from its receipt before handoff; Portavoz records the cancellation, while an unverified change keeps the waiting run visible for retry.
- **🧹 Dismiss a proposed Skill once** — Decline an inert proposal from Settings without exposing its meeting or calendar identity; it stays gone when the original surface refreshes, while an unverified change keeps the row available.
- **✨ Proposed Skills explain themselves before you act** — Settings now shows why a real meeting, commitment, or calendar surface proposed each Skill and the exact data categories it may use, without storing the title, transcript, preview, destination, or recipient.
- **🗂️ Skill activity finds the runs that need you** — Switch between recent, waiting, attention, and completed Skill runs without stale rows or scanning the full execution history.
- **🧾 Skill receipts explain what happened** — Open any recent Skill run to see its content-free confirmation, attempts, failures, retries, and completion timeline without exposing meeting material or running anything again.
- **🧩 Split and merged transcript fixes stay searchable** — Search, Ask, and Spotlight now follow the rows you actually see, while every result keeps its exact accepted source evidence and undo restores the original matches.

## August 11, 2026

- **🛡️ Skill switches no longer look like sharing consent** — Settings now distinguishes actions with no direct network handoff from Skills that may share outside Portavoz, while reminding you that every run still requires approval.
- **✨ Semantic search prepares when you choose** — Intelligence Settings now shows whether Apple's private bilingual search assets are ready and lets you prepare them explicitly, while exact search keeps working before, during, or after a failed attempt.
- **🎭 Apuntador rechecks your transcript fixes** — When an answer becomes stale, refresh the complete set on demand from the corrected transcript; Portavoz keeps the previous cards if the model or final save cannot finish safely.
- **🧠 Semantic search learns your transcript fixes** — Corrected wording becomes privately searchable after ordinary background indexing, while undo instantly restores the accepted result.
- **🔎 Spotlight respects your transcript fixes** — Corrected wording replaces the stale text in private system search, outdated summaries stop matching, and undo restores the accepted material.

## August 10, 2026

- **🔗 Secret Gists publish only what you approve** — Review the exact Markdown and audience warning, publish one unlisted GitHub Gist, and keep an honest local receipt even when the remote outcome cannot be proved.
- **🕒 Skill approvals now really expire** — Leaving a preview open no longer renews its 15-minute confirmation window each time you retry; review a fresh proposal before anything can run.
- **✉️ Email recaps stop at your Send button** — Review the exact subject and body, choose recipients in your email app, and keep Portavoz from sending on its own.
- **🔎 Your private work is native in Spotlight** — Find meetings, canonical people, and confirmed commitments through one protected local index on Sequoia and Tahoe, without duplicate meeting results or exposing extra evidence fields.

## August 9, 2026

- **🧭 Open exact work from Shortcuts** — Choose a meeting, person, or confirmed commitment and Portavoz opens its exact private destination with clear recovery if it changed.
- **⏹️ Stop a recording from Siri or Shortcuts** — Portavoz now exposes a native Stop action beside Start, brings the live session forward, prevents competing stops, and tells you exactly what to do when capture is not ready or needs recovery.
- **⏰ Commitments can become reminders** — Preview one exact confirmed commitment, grant Reminders access only when you choose, verify the destination list, and keep a durable local receipt after creation.
- **🗓️ Your next meeting comes with a brief** — The menu bar now proposes one exact cited preparation for the next calendar event; review it before anything runs, dismiss it for that event, or confirm it locally and keep a durable receipt in Skills Settings.
- **🔁 A failed Skill can really try again** — If a local draft handoff fails, its reason stays beside the confirmation and retry keeps the original durable attempt instead of getting blocked as a duplicate.
- **🎙️ First Listen stops when you move on** — Continuing or skipping setup now closes its microphone and Tahoe caption work when you leave the step; cold Apple speech preparation also finishes before the mic opens, so it cannot build an unseen audio backlog.
- **🛟 A broken library no longer closes Portavoz** — If the database cannot open, Portavoz now stays in a focused recovery screen where you can retry, save a verified copy, or export private launch diagnostics while the original library remains untouched.
- **⚡ Large libraries answer semantic searches faster** — Ask and Library now reuse macOS's file-backed database pages on internal storage, cutting the measured 100,000-vector p95 from 126–129 ms to 63–67 ms without loading the corpus into app memory.
- **🎛️ One place to control every Skill** — Settings now shows what Portavoz can run today, what is still planned, a global pause, individual switches, and recent receipts. Pause never forgets your choices, and a disabled Skill is checked again before anything runs.
- **⌨️ Global dictation handles unusual keyboard sources safely** — A missing, wrong-typed, or truncated third-party keyboard-layout property now falls back to the standard paste shortcut instead of risking an abrupt exit.
- **🧾 Skill previews now mean exactly what they show** — If a meeting changes while a skill confirmation is open, Portavoz asks you to review the fresh result instead of copying different text; a rejected clipboard write is reported as a failure, and a run cannot be dismissed while it is already executing.

## August 8, 2026

- **✳️ Portavoz now proposes, you confirm** — A processed meeting sprouts a sparkles menu with its first skills: draft the recap onto your clipboard or export a text-only package, each behind a preview of the exact result, an explicit confirmation, and a durable receipt in the meeting's trust rail. Decline once and it never asks again; nothing ever leaves your Mac.

## August 7, 2026

- **↩️ Un-file a decision from a topic** — The confirmed badge on a decision now opens a menu where you can take back a topic link you no longer stand behind; the decision stays confirmed, and the history keeps the retraction.
- **🔔 Reminders heal themselves after you flip notifications** — If you deny notifications and later allow Portavoz in System Settings, coming back to the app is enough: reminders notice and start scheduling, with a direct button to the right Settings pane when they are off.
- **🧠 The meeting memory graph rebuilds in seconds, not minutes** — A full rebuild of the longitudinal memory graph on a 10,000-meeting library dropped from about 18 minutes to under half a minute, so answers come back sooner after an update resets it.
- **🔎 Corrected lines stay findable** — Fix a word in a transcript and search now finds the line by its corrected text instead of losing it, the stale wording stops matching, and changing only who said a line no longer hides it from search.
- **✅ Decisions you can confirm and file by topic** — Turn a generated decision into confirmed meeting truth with one click, optionally naming the topic it is about, and ask later what was decided about that topic knowing only confirmed decisions answer.

## August 6, 2026

- **⌨️ ⌘K always answers** — Pressing Enter in the command palette now always produces an answer or an honest failure, instead of occasionally leaving the results on screen with nothing happening.
- **🗣️ Live speaker names stay on the right line** — Who-said-what during the meeting is now placed by the recording's own clock, so labels no longer drift earlier as the meeting goes on.
- **📁 A folder move that fails leaves your library exactly as it was** — If moving your recordings folder cannot finish, Portavoz puts everything back where it was instead of leaving recordings in a place it can no longer find — and if it genuinely cannot undo the move, it tells you how many recordings are in which folder instead of claiming nothing was lost.
- **🔇 A damaged audio file keeps every channel** — When an imported or compressed file is missing part of its audio, Portavoz now still transcribes the part it could not fully inspect instead of treating it as silence.
- **⚡ Heavily corrected meetings open fast again** — Meetings with hundreds of edits no longer slow down every time you open them.
- **🎙️ A transcription hiccup at Stop no longer costs you the ending** — If live transcription fails while the recording is being finalized, Portavoz now re-transcribes from the saved audio instead of keeping only the part it managed to hear.
- **🛡️ Moving your recordings folder waits for the meeting** — Changing the recordings location while you are still recording is now refused with a clear message instead of moving the file the recording is being written into.
- **⏳ Processing no longer gets stuck after a crash** — If Portavoz is quit or crashes while a meeting is still being processed, the work now resumes on its own instead of leaving the meeting spinning until you relaunch twice.
- **▶️ Opening a meeting no longer quits Portavoz** — Recordings with rapid back-and-forth turns now open and play normally instead of closing the app when clear playback ducked between turns too quickly to be possible.
- **✨ Your automatic summary stops going missing** — When the automatic pass loses track of a transcript it just finished, Portavoz retries it against the saved meeting instead of quietly giving up, and says so beside Generate summary whenever a summary really is not coming.

## August 3, 2026

- **📊 Private quality learns from your reviews** — See a local 90-day advisory scorecard for kept suggestions, owner accuracy, evidence coverage, and time to confirm without exposing meeting text or automating your decisions.

## August 2, 2026

- **🧭 Suggestions stay suggestions** — Triage evidence-backed generated work across meetings, dismiss or defer it, and reopen the exact source before confirming anything.
- **🧹 Clearing a reminder now sticks** — Dismiss a private commitment alert from Notification Center and Portavoz remembers that choice instead of silently scheduling it again.
- **⏰ Snooze without moving the deadline** — A private commitment alert can remind you again in 15 minutes while its confirmed due date and local history remain intact.
- **📝 Meeting review stays clickable** — Long summaries, notes, and commitment reviews now scroll above the transcript, while transcript corrections and the playback dock keep separate, reliable pointer targets.
- **🔔 Reminder alerts return to Radar** — Tap a generic local due-date alert to open the private Commitment Radar; exact delivery is recorded once without exposing commitment text or reviving stale work.
- **🔔 Private reminders wait for your permission** — Enable generic local alerts only for confirmed due commitments from Radar; normal launch never asks or polls in the background.
- **✅ Radar actions keep history** — Complete, restore, or change a confirmed commitment's due date directly from Commitment Radar while Portavoz keeps every change local and traceable.
- **🎯 Commitment Radar keeps promises in view** — Filter confirmed work by owner, due date, or activity, inspect its source and history, and reopen the exact source meeting without mixing in unconfirmed AI suggestions.
- **🙋 Commitments know when they are yours** — The confirmation editor now distinguishes “Me” from an exact participant and from no owner, so personal work stays explicit across review and future follow-up.
- **✅ Commitments wait for your confirmation** — Review the exact transcript evidence, edit ownership or deadlines, and confirm, defer, or dismiss a proposed commitment without turning an AI suggestion into user truth.
- **📤 Corrected words travel safely** — Markdown, PDF, SRT, WebVTT, terminal, and Gist exports now use the corrected reading, can disclose correction provenance on request, and keep every playback time tied to the original recording.

## August 1, 2026

- **🔄 Transcript fixes keep AI honest** — Editing a transcript now marks older summaries and Apuntador answers as outdated, regenerates summaries from the corrected words on request, and keeps stale corrected lines out of search instead of presenting them as current.
- **✂️ Shape the transcript, keep the source** — Split a line, explicitly merge adjacent speech, or hide noise while Portavoz preserves the accepted recording and keeps every hidden line ready to restore.
- **✏️ Fix the transcript without losing the recording** — Correct a line or its speaker from Meeting Detail, inspect the immutable original and correction history, and undo later without rewriting evidence; every edit keeps a durable lineage for downstream features.
- **⚡ Long transcripts stay on the right line** — Playback, chapter jumps, and citations now use one indexed transcript snapshot, so large meetings stay synchronized and external search results reveal the matching row even while audio is still loading.
- **✅ One trustworthy task list** — A generated `Action Items` or `Pendientes` appendix no longer appears beside the same typed To-dos; older summaries without typed tasks still keep every original line.

## July 31, 2026

- **⚡ Ask shows evidence before the answer** — Exact bilingual citations appear immediately while local semantic matching and answer generation continue, with clear progress and cancellation.
- **🪶 Long recordings finish without a memory surge** — Capture now reuses bounded audio buffers and streams final checksums in short-lived blocks, so multi-hour Stop preserves every frame without retaining a recording-sized heap.
- **🛟 Library backups survive a restart** — If Portavoz closes during a whole-library Markdown backup, the next launch now validates the exact saved work and resumes without overwriting or republishing completed files; ambiguous or conflicting evidence stays untouched instead of being guessed safe.

## July 30, 2026

- **🧹 Crashed backups clean up privately** — Portavoz now removes abandoned current-format backup stages after a terminated export while leaving another running app instance untouched.
- **⏸️ Backups step aside mid-export** — Starting a recording now pauses a whole-library Markdown backup at a clean checkpoint and resumes from the same library snapshot without exporting completed meetings twice.
- **📚 Backups wait for the meeting** — A whole-library Markdown backup requested during recording now stays pending before reading your library and resumes automatically after Stop without asking for the folder again.
- **☁️ iCloud catch-up protects live calls** — Including an existing library now yields to active recording and resumes from a durable checkpoint instead of competing with capture.
- **🔄 Semantic recall resumes by itself** — Portavoz now continues pending local semantic indexing after launch, meeting changes, and recording completion, using only Apple language assets already installed on the Mac and never a background polling timer.
- **⏸️ Semantic backfill yields to recording** — Starting, active, and finishing capture now stop new local indexing batches; an admitted batch commits before pausing, and its remaining rows resume later without losing exact search evidence.
- **🧭 Semantic search shares the work** — Library and Ask now use one local indexing lane, avoiding duplicate background AI work while exact search stays instant.
- **〰️ Waveforms stop when you leave** — Closing a long meeting now cancels obsolete full-audio waveform work, so repeated review navigation stays responsive without changing the recording.
- **🪶 Long meetings keep their footing** — Live paragraphs and talk balance now do fixed recent-window work while Portavoz still keeps the complete transcript for Stop, recovery, and Refine.
- **🎚️ Hear distortion before it harms the transcript** — Portavoz now warns when the other participants' incoming audio stays at the digital ceiling, so you can fix the call source before live captions lose more accuracy.
- **🧭 One question, one Apuntador card** — A growing live question now updates its existing answer instead of leaving near-duplicate or contradictory cards, and generated questions use normal sentence case instead of headline-style capitalization.
- **✅ Decisions are not tasks** — Speaker-prefixed decision restatements no longer reappear as action items; only concrete future commitments survive as work to do.
- **📝 Live summaries do less and stay coherent** — Captions and notes now wake one bounded summary cycle instead of a permanent timer; long-call backlog is processed in small batches, and a failed or cancelled pass cannot leave half-applied summary state.
- **🧭 Apuntador keeps long calls light** — Live question help now runs one answer at a time and retains only the newest waiting question; turning it off, stopping, or starting another recording cancels obsolete work before it can appear.
- **⚡ Live translation wakes only when needed** — New captions, language changes, and download approval now wake translation immediately; small batches surface the first translated lines sooner without a permanent background poll.

## July 29, 2026

- **⚡ Recording meters stay light** — Portavoz now measures each saved audio chunk once and keeps only the newest visual level update, so long calls stay responsive without dropping audio or weakening microphone and system-audio warnings.
- **🎙️ Large AI tasks yield to live recording** — While a recording is protected, Portavoz avoids keeping Whisper and the built-in MLX summary model loaded together on unclassified or constrained Macs: an idle model yields immediately, while a busy one gives you clear guidance to finish the recording first.
- **🧹 Idle AI yields under pressure** — When macOS reports memory or serious thermal pressure, Portavoz immediately unloads only idle on-device model runtimes; active recordings, Refine, Ask, and summaries keep their exact leases until they finish.
- **🧠 Ask stays warm between questions** — Library semantic search and Ask now share one on-device language model per Portavoz process, avoiding repeated setup while exact per-operation leases prevent release during indexing or retrieval.
- **👥 Speaker memory stays meeting-scoped** — Live captions, Refine, imports, and voice suggestions now reuse verified Core ML weights without reusing a meeting's speaker database, preventing one conversation's clusters or enrolled identity snapshot from leaking into another.
- **🧠 Stable Whisper handoffs** — Refine and Import now keep the exact selected quality model until their work finishes, so another operation or Settings change cannot swap the engine midway through a transcript.
- **🎧 Audio-device switches stay crash-free** — Moving between Mac speakers, the built-in mic, AirPods, and other routes now retires the old audio graphs before fresh ones take over; burst notifications cannot reinstall the same mic tap or race Stop, and Portavoz keeps the original meeting timeline.
- **🎙️ Start asks before touching the mic** — A fresh install now resolves the one-time macOS microphone permission before Portavoz prepares the audio device, avoiding a recording screen that can remain stuck while Core Audio waits.

## July 27, 2026

- **🔤 Insights speaks naturally** — One conversation now appears as “1 meeting,” while larger counts keep the plural in both English and Spanish.

- **🎧 Clear playback, original recording** — Finished calls now default to a reversible channel-aware mix that removes the delayed loudspeaker copy from your microphone while keeping the untouched original one click away; mic-only recordings are never filtered.

- **✕ AI suggestions can take no for an answer** — Titles, speaker names, meeting structures, and summary retries now have a tiny dismiss action, so an irrelevant idea leaves without changing the meeting.

- **⚡ Live translation catches the current sentence** — Long turns can translate before the next speaker arrives, refresh as they grow, and stream into a labeled indigo rail that cannot be mistaken for what was actually spoken.

- **🔎 Search by language, accents, and meaning** — Exact Library search ignores Latin accents and keeps bilingual meeting terms; when Apple's local language assets are ready, private semantic matches are appended without pushing precise hits down.

- **🪶 A calmer recording screen** — Mic meters and live captions now refresh inside narrow UI boundaries, keeping Stop, translation, Apuntador, and notes responsive during busy calls.

- **🛟 Recovery that explains what is safe** — “Recording needs recovery” now says the saved audio is intact and that Refine creates a reviewable draft before anything can replace the current transcript.

- **🌎 One search, both languages** — Library search now pairs common English and Spanish terms on-device, so `august` can find `agosto`; clicking a result opens the exact transcript moment instead of the start of the meeting.

- **🔴 Your live recording is never lost behind the Library** — Browse an older meeting while Portavoz records and the main sidebar action becomes **Return to recording**, taking you back to the active timer and Stop control without starting a second session.

- **🗣️ Live captions that read like people, not audio channels** — Tightly timed two-word and rolling speaker echoes no longer alternate between Me and Them, while consecutive rows from the same known voice form one readable paragraph without merging two still-unknown speakers.

- **🧭 Recording controls that explain themselves** — Apuntador, Catch me up, question suggestions, translation, and the HUD keep their labels when space allows and expose native hover help when the window is narrow.

- **⬇️ Whisper tells you what it is really doing** — Portavoz now distinguishes checking verified files already on your Mac from downloading missing model data; Dev reinstalls and ordinary updates continue using the stable model store outside the app bundle.

- **🧭 One clear recording action** — Shortcuts now shows one Portavoz “Start recording” action instead of an unsupported automatic duplicate; add the Portavoz-icon action to your own shortcut once, then run that shortcut from Shortcuts, Spotlight, or Siri.

- **🎙️ “Start recording” that macOS can actually find** — Portavoz Dev now has its own system identity and handles the action inside the exact app Siri or Shortcuts launched instead of letting macOS pick another installed build.

## July 26, 2026

- **⏱️ A recording clock that stays readable** — Starting from Shortcuts, Spotlight, or a compact window can no longer squeeze the live timer into a vertical stack; elapsed time remains a clear, single-line clock.

- **⚡ Portavoz in your Shortcuts** — "Start recording" is now a native action: wire it into any Shortcut, then launch that saved shortcut from Spotlight or Siri. No more URL-scheme workarounds — though `portavoz://record` keeps working for the tools that use it.

- **🤫 Apuntador answers even when the room goes quiet** — Before, a question needed the NEXT person to speak before Portavoz could react; if everyone waited silently for your answer, no card ever came. Now two seconds of silence is enough — even when you enable Apuntador after the question is already visible — so it reacts exactly when everyone is looking at you.

## July 25, 2026

- **📨 The recap you actually send** — After a meeting, Portavoz drafts the message: what was decided and who owes what, in the meeting's language. Pick a person and it leads with their commitments; pick Email, Slack or Markdown and it arrives shaped for that. Edit anything, then copy it or use the share sheet — Portavoz never sends it for you, and the transcript is never included.
- **📝 Your notes, enhanced** — A new "My notes" section in every meeting shows exactly what you typed, and one click expands each note with what the transcript says around that moment — your words stay verbatim in bold, the AI only adds the facts. Regenerate it in Spanish or English anytime; your raw notes are never touched.
- **🎯 Objectives that check themselves off** — Write what the meeting should achieve before it starts; as the conversation genuinely covers each objective, Apuntador ticks it (with a spark so you know it was him), and the summary reports what stayed open. You can always check or uncheck by hand.
- **💡 "What should I ask next?"** — One click and Apuntador suggests one or two questions worth asking right now — grounded in what was just said and in your still-open objectives, in the meeting's language.
- **⚖️ A talk-balance meter that keeps you honest** — A small bar next to the mic meter shows your share of the last five minutes; it turns amber only when you have really been carrying the conversation. Measured, never judged.
- **🧭 An MCP server your agent can trust blind** — Portavoz's local MCP server now introduces itself with its contract: strictly read-only, everything on your Mac. Long transcripts arrive in tidy pages that say exactly how to ask for the next one, and search accepts a result limit — no more one-shot megabyte walls.

## July 24, 2026

- **🛟 Stop always saves the recording** — If optional live or Apuntador content cannot be stored, Portavoz retries the complete handoff once and then preserves the strongest valid transcript, notes, and finalized audio with an explicit recovery path instead of leaving the call unfinished.
- **🌐 Refine keeps every speaker's language** — Automatic Refine no longer forces one meeting-wide language, so Spanish, English, and mixed-language turns remain in the language each person actually spoke; fixed English or Spanish stays available as an explicit recovery choice.
- **🧹 Live captions without speaker echo** — When speaker output returns through the microphone, Portavoz now keeps the direct system caption and removes the matching mic duplicate while preserving short acknowledgements and genuinely overlapping speech.
- **🪪 To-dos name only confirmed speakers** — Generated actions can use an owner only when it uniquely matches the meeting cast; duplicate display names stay unassigned, while an exact speaker label keeps the correct identity.
- **⬇️ Whisper that stays ready** — Refine and Import now say when they are preparing and verifying Whisper, download only when a model is actually missing, and keep verified models outside the app bundle across Dev reinstalls and normal updates.
- **🌍 Translation without language pop-ups** — Mixed-language calls now translate each completed turn from its own detected language, leave same-language or uncertain text untouched, and let an unsupported language stay original without blocking later supported turns.
- **📖 Read live captions at your pace** — On every supported macOS version, scroll up and new captions no longer pull you back or blur the history; text stays sharp until you choose **Jump to live**.
- **🎙️ Recording starts without taking the app down** — If macOS temporarily exposes no usable microphone route, Portavoz now stays open and shows its recoverable recording error instead of crashing while preparing audio.

- **📋 Meeting templates that show their cards** — Three new summary structures join the deck: Discovery, Postmortem, and Retrospective. Every template now lists the sections it produces right in the picker — in Spanish — so you know what you'll get before regenerating, and Spanish summaries finally title their task list "Pendientes".

## July 23, 2026

- **🖱️ Dictate with a mouse button** — Hold the middle or an additional mouse button anywhere on your Mac, speak, release: your words land where your cursor is. The click stays with Portavoz — the app under the pointer never sees it — and the keyboard hotkey keeps working exactly as before.
- **📔 A dictation dictionary that types it your way** — Teach Portavoz exact spellings ("k8s" → "Kubernetes") that apply every time you dictate, let it drop filler words in Spanish and English, and pin dictation to one language when a mixed room confuses auto-detect.
- **🎬 Subtitles from any meeting** — Export a diarized SRT or WebVTT straight from the meeting: caption-sized cues with speaker names, exact millisecond timing, ready for video editors and players.
- **🧯 Refine that survives a busy GPU** — If the speech model cannot load on the accelerator (another app hogging the GPU, a stale graphics context), Portavoz now retries once on the CPU instead of failing the refine — slower, but your transcript still arrives.
- **🛡️ Recording that leaves your call alone** — Portavoz no longer takes over macOS voice processing when a meeting or dictation starts, so participant playback is not ducked and the meeting app keeps control of your microphone; duplicate speaker bleed is cleaned from the transcript afterward.

## July 22, 2026
- **🪪 Name suggestions that stop guessing you** — Your own name (and its short forms) can no longer be proposed for other speakers, a name claimed by several speakers at once is treated as no evidence at all, voice matches now outrank text guesses for the same person, and the cast row wraps cleanly instead of squeezing chips into slivers.
- **⏪ "Catch me up" during the meeting** — Zoned out or joined late? One click recaps the last five minutes in 2-4 bullets, on-device, without touching the recording — and on Macs without Apple Intelligence it says so honestly instead of hiding.
- **🎭 Companion is now Apuntador** — The live meeting copilot takes its definitive name: the theater prompter who whispers your line from the wings. Same feature, same privacy, a name that says exactly what it does — in both languages.
- **🛡️ AI that can't be talked into misbehaving** — Spoken "ignore your instructions" stays quoted meeting content across summaries, translations, naming, chapters, briefs, Ask, and Companion; a drifted answer ("As an AI...") is dropped instead of shown on a card.
- **🔐 Dictation stays out of password fields** — Portavoz checks the focused field at the last possible moment and refuses to type when macOS cannot verify it, so a focus change or Accessibility hiccup cannot turn spoken words into a visible secret.
- **🎙️ Dictation keeps your last word** — Capture timing now begins with the real microphone stream, keeps a beat past release, and cancels safely during a cold model start; accidental taps, duplicate stops, and stale sessions cannot paste or leave the mic listening.
- **📋 Dictation that respects your clipboard** — Images, files, and styled text are restored without advertising empty formats or overwriting a clipboard manager; layout-aware paste waits for every hotkey finger and visibly refuses instead of triggering a different shortcut.

## July 21, 2026

- **🗣️ One clear live-caption failure** — If live captions cannot start, Portavoz now shows that terminal explanation once instead of also promising that translation will begin when captions arrive.
- **⏹️ Know when the call is over** — If remote audio stays disconnected for two minutes, Portavoz keeps your microphone safe but brings forward a clear Stop action instead of recording unnoticed. Multi-hour files now finalize on a utility worker, and the redacted support file reports per-channel health and duration plus transcript counts without paths, checksums, or meeting content.
- **🧹 Cleaner transcripts, trustworthy sources** — Refine now removes punctuation-only rows from every audio channel, legacy noise never enters summary prompts or citations, source links survive only when the cited speech actually supports the claim, and a decision copied verbatim can no longer masquerade as a to-do.
- **⚡ Live captions that join the meeting when ready** — Start recording immediately on a cold Mac; as soon as the verified local speech model finishes preparing, live captions, translation, and speaker hints connect automatically while the saved audio still guarantees a complete transcript after Stop. Translation now shows preparation, download, unsupported-pair, and automatically retrying failure states instead of silently doing nothing, and an old language can never leak back after you switch targets.
- **🛟 Remote audio that cannot disappear silently** — If the call channel stops delivering audio while your microphone keeps recording, Portavoz now warns you immediately, rebuilds the system tap without ending the recording, retries while the outage continues, and confirms when remote capture returns. A terminal capture failure stays distinct from a call-ended nudge and clearly asks you to restart recording.

## July 19, 2026

- **🌐 Errors that speak your language** — Voice enrollment, remember-voice, refine, and export failures now explain themselves in the app's selected language instead of falling back to English developer text.

## July 18, 2026

- **🧾 A privacy receipt that also counts iCloud** — The meeting privacy receipt now discloses when your encrypted private-iCloud copy exists: once iCloud confirms storing a meeting's text, the receipt says so permanently instead of claiming everything stayed on this Mac.
- **🛡️ Models that are truly ready** — Portavoz now marks Whisper and built-in summary models available only after every pinned artifact passes SHA-256 verification, serializes install/delete races, and shows an honest checking state instead of trusting one file, a stale check, or a partial download.
- **🛡️ Audio compression keeps every original safe** — Portavoz now converts all meeting channels as one operation, refuses to replace an existing file, and removes raw audio only after every compressed channel verifies; a failure leaves the complete recording ready to retry.
- **✏️ Honest meeting titles** — AI title, structure, and chapter suggestions stay tied to the meeting revision that produced them; a failed title save keeps its chip and error visible instead of looking accepted.
- **🛡️ Settings actions that tell the truth** — Microphone discovery, recording-folder moves, and remembered-voice deletion now keep device work behind one reliable workflow; choosing the current folder is a safe no-op, and failed destructive voice actions stay visible instead of looking successful.
- **🧭 Local intelligence that is actually ready** — Portavoz now recommends Ollama only when a chat-capable model exists, keeps every explicit provider choice intact, and gives RAM/disk guidance in the app's selected language instead of mixing languages.
- **🪪 Speaker names with honest evidence** — Name suggestions now distinguish a real transcript line from a calendar candidate, reject short-name substring accidents, and keep name or voice chips visible when saving fails instead of looking accepted.
- **🗣️ Voice enrollment that tells the truth** — Portavoz now rejects unusably short or invalid samples before saving your identity, keeps personalized Companion guidance in your chosen language, and leaves a failed delete visibly enrolled instead of falsely claiming your encrypted voice and key are gone.

## July 17, 2026

- **📅 Preparation that opens, every time** — Upcoming agenda rows now open their source-grounded meeting brief without a native sidebar selection race sending you into the neighboring recording.
- **👋 One welcome, whichever window stays open** — First-run guidance resolves once for the app and follows an active main window if the window that started it closes, instead of disappearing or competing with another sheet.
- **🔐 A privacy ledger that never guesses** — Settings now counts live meetings, allocated recording space, and encrypted voices independently; an unreadable source says unavailable instead of pretending it is zero, and persistent app surfaces say local-first with explicit opt-in transfers instead of making an absolute network claim.
- **⌘K that always listens** — Ask and the command palette now share one local answer path with exact source jumps; the floating field reliably accepts typing, and closing or reopening it cancels stale searches instead of letting an old answer appear later.
- **🔎 One Ask, everywhere** — The full Ask view, ⌘K palette, CLI, and local MCP now use the same private search-and-answer path. Closing or replacing the palette cancels stale work, generation failures keep useful citations, and every source still jumps to the exact meeting moment.
- **🗄️ Backups that finish safely** — Export your whole library with visible progress and a truthful partial-result count; Portavoz now keeps existing files untouched, isolates an unreadable meeting, and publishes each portable Markdown file atomically.
- **📌 A menu bar that stays current** — Recent meetings and pending commitments now refresh from live local data when the resident panel opens or your library changes, instead of keeping an old one-shot snapshot.
- **🧭 Sync commands never get stuck** — If Pause makes an already queued sync unnecessary, Portavoz now skips that stale step and continues with your next explicit sync action in order.
- **🔗 Source jumps never get lost** — Click a summary, decision, to-do, or Companion source as soon as a meeting opens and Portavoz now remembers the exact audio moment while a long waveform finishes preparing, instead of focusing the words but leaving the playhead behind.
- **☁️ iCloud sync that asks first** — Opt in from a bilingual Settings pane, see whether this Mac is local-only, syncing, paused, retrying, or needs attention, and choose separately whether to include older meetings. Only encrypted meeting text and portable metadata use your private iCloud database; audio, local paths, voiceprints, secrets, and embeddings stay on this Mac.
- **📍 Your current view stays put** — Transcript evidence, corrections, and background library refreshes no longer kick you out of Meeting Detail, Ask, Insights, or a recording.
- **🧭 Summary history stays in order** — Meeting Detail now uses a stable version tie-break when two summary snapshots land within the same millisecond, so the newest version cannot appear behind an older one after import or sync replay.
- **💬 Companion answers show their sources** — Saved Companion cards now separate the exact question moment from the transcript passages that supported a context answer. Click either source to focus its words and audio; changed or deleted evidence disables the jump instead of pointing somewhere misleading.
- **✅ Every to-do keeps its proof** — Action items can now show the exact transcript moments where the commitment was made. Completing a task never detaches its source, while changed or deleted evidence disables navigation instead of pointing at the wrong words.
- **📌 Every decision points back to the meeting** — Decision bullets can now show the exact transcript moments that support them. Click a source to focus the matching words and audio; changed or deleted transcript evidence disables the jump instead of showing a misleading citation.
- **✍️ Correct the claim, keep the original** — Add a private correction or mark a generated overview unsupported without rewriting what the model produced. Clear removes the correction text, and the review travels only when you explicitly export the `.portavoz` meeting.
- **🔗 Summaries that show their work** — A generated overview can now show the exact transcript moments that support it. Click a source to focus the matching words and audio; if Refine changes the transcript or evidence disappears, Portavoz disables the jump instead of pretending the old source is still valid.
- **🧠 Remember people, only when you say so** — After naming a speaker, explicitly link them to a private on-device person so future meetings can recognize the same name. Ambiguous matches always ask which person you mean, Refine never guesses that a new voice cluster is the same human, and encrypted voice-memory checks no longer block the meeting interface on Keychain access.
- **🔎 Reliable private Spotlight** — Meeting search now refreshes through a protected on-device index that coalesces busy edit bursts, retries indexing failures, and stays responsive even for very large libraries. A measured 100,000-meeting projection falls from 22 seconds to 426 ms with the same searchable content.
- **⚡ Hour-long waveforms without the wait** — Portavoz now scans each audio channel in vectorized bucket spans instead of visiting every sample in Swift. A measured 56-minute dual-channel recording generates its complete waveform in 109 ms, with repeated generation around 70 ms and no persisted cache to become stale.
- **⚡ Semantic Ask answers at library speed** — Local semantic retrieval now streams and scores only the vectors it needs, keeps a tiny exact top-k, and loads full passages only for the winners. At 100,000 segments, measured retrieval falls from 325 ms to 91 ms without a new database extension, schema migration, cloud service, or approximate results.

## July 16, 2026

- **⚡ Ask stays fast as your library grows** — Local meeting Q&A now ranks small per-term FTS candidate sets and rewards passages backed by multiple query terms instead of scoring one enormous OR union. At 100,000 segments, measured lexical retrieval falls from 111 ms to 67 ms while answers receive the complete source segment rather than a clipped search snippet.
- **⚡ Long meetings open without the wait** — Meeting health now skips transcript history that provably cannot overlap while preserving older long interruptions. A 5,000-segment meeting reaches first content in 92 ms instead of 522 ms, and the measured startup hang is gone.
- **🛟 Recording errors with a way forward** — Start and Stop failures now show a stable reference and the right next action: retry, open preserved audio in your Library, or open private local diagnostics. Raw system errors stay out of the interface and support file.
- **🩺 Private recovery evidence** — Export a redacted local support file without meeting text, prompts, secrets, full URLs, or paths. Meeting Detail now explains stalled local processing and lets you safely retry it while preserving the recording, transcript, and durable job evidence already saved.
- **🔐 A privacy receipt for every meeting** — Meeting Detail now says whether tracked processing stayed on your Mac or a remote transfer was attempted, including its purpose, destination host, and time without duplicating transcript or summary content. Older meetings clearly show when tracking began instead of making an unverifiable all-local claim.
- **🍺 Homebrew that opens like the DMG** — The app inside every release now carries its own notarization ticket before the disk image is built. Package-manager installs no longer depend on Gatekeeper finding an online ticket that only the outer DMG had, and every release verifies the extracted app before publication.
- **✨ Refine loads only what Refine needs** — The quality pass no longer waits for or fails with the unrelated live-caption model. Whisper starts the draft, speaker separation joins only when needed, and a diarization problem still leaves an honest reviewable transcript instead of losing the whole pass.
- **🧭 Intelligence that fits your Mac** — Sequoia now gets a feasible local summary choice instead of an impossible Apple default. Generate Summary takes you straight to the right setup, your selected provider never changes behind your back, and Companion clearly explains when macOS 26 is required.
- **⬇️ Whisper ready before Refine** — Prepare Turbo or Compact directly from Settings, keep the verified download running after that window closes, and let Refine or Import reuse it instead of making the first quality pass feel stuck.
- **🎙️ Record now, transcribe safely after** — A fresh Mac no longer makes you wait for local speech models before the first recording. Portavoz starts saving audio immediately, prepares verified models in the background, and durably recovers the complete transcript after Stop if live captions were not ready or one caption lane failed.
- **🛟 Stop means safely saved** — Fresh recordings no longer trip over submillisecond timestamp precision when they close. Audio, transcript, and the durable follow-up job now cross the atomic handoff immediately instead of showing a reservation error and waiting for launch recovery.

## July 15, 2026

- **⚡ Meeting exports stay responsive** — A `.portavoz` bundle now reads optional full-length audio and builds its JSON away from the interface, from one consistent meeting snapshot. The native save panel, format-v1 compatibility, notes, latest summary, Companion cards, and missing-channel behavior stay intact.
- **🛡️ Meeting bundles import whole or not at all** — A `.portavoz` file now restores its transcript, cast, summary, notes, Companion, and optional audio together. Embedded audio is limited to safe meeting channels and playback formats, and a failed import removes its staged copy instead of leaving a partial meeting or a file outside its fresh folder.
- **🛡️ Refine is reviewable, cancellable, and atomic** — Stop a long quality pass without touching the transcript you already trust. Applying a reviewed draft now installs its language, speakers, and words together, rejects stale drafts if the meeting changed underneath them, and keeps every older summary safely in history.
- **📥 Audio imports stay responsive and clean** — Drag in a long recording without freezing the Library while Portavoz copies it. If required preparation, transcription, or saving fails, the incomplete meeting and its private staged audio are rolled back together instead of leaving hidden files or a partial entry.
- **🧩 Your chosen summary structure stays put** — Regenerate a meeting as a Standup, 1:1, Planning note, or your own custom structure and Portavoz now keeps that newest version on screen after every refresh. Older structures remain safely preserved in history, and cache hits stay scoped to the structure you selected.
- **⚡ Stop recording, open it now** — Your meeting opens as soon as its local audio and transcript are safely stored; speaker cleanup and the summary continue durably in the background and resume after a restart instead of keeping you on the recording screen.
- **🛟 Interrupted recordings come back on launch** — If Portavoz or your Mac stops between capture and saving, Portavoz now revalidates the local CAF and restores it to the library without waiting for AI. Ambiguous copies are preserved instead of overwritten or deleted.
- **🔒 Audio appears only when it is whole** — Each channel now records behind a recovery filename, verifies its CAF structure, duration, size, checksum, signal levels, and health, then appears for playback in one atomic step. Portavoz preserves the recovery file instead of overwriting an existing recording or exposing a half-written channel.
- **🛟 Your recording exists before AI does** — Portavoz now creates the meeting and reserves each audio channel before capture starts. If transcription or processing fails after audio was written, the recording stays discoverable in your library instead of disappearing with the error.
- **🌍 Every voice keeps its language** — Auto-detect now preserves the language each person actually spoke in mixed meetings and after Refine. A separate Summary language setting consistently controls generated output for recordings, imports, live summaries, and regeneration without translating the transcript.

## July 14, 2026

- **🗑️ Trash stays out of Insights** — Deleted meetings no longer influence talk balance, frequent people, findings, summaries, or action-item totals. Restore one and those exact library projections return with it.
- **📦 The Companion travels with the meeting** — Exporting a `.portavoz` meeting now includes its saved Companion answers and “asked you” pings. Import it on another Mac and the review rail arrives intact, with fresh internal IDs just like the rest of the meeting.
- **🔒 Meeting-app capture means the meeting app** — Direct capture now includes recognized call apps and their audio helpers without quietly pulling in music, notifications, or other unrelated apps. If no supported call app is running, Portavoz tells you that it falls back to system audio.
- **🧹 Clean noise without losing quiet sentences** — Low confidence still removes tiny mic fragments, but it no longer throws away a full sentence just because the speaker was quiet. Confident acronyms such as “ML” survive too.
- **✦ Every chapter keeps its own words** — A noisy chapter can look ahead for a readable label, but never into the next chapter. Topic headings and excerpt fallbacks now stay faithful to the section they describe.
- **📖 Chapters you can actually skim** — Chapter titles are now short topic headings ("Subscriber IDs", "Endpoint decommission") generated on-device, instead of a verbatim opening line like "Okay" or "I mean…". Falls back to the real excerpt when Apple Intelligence isn't available.
- **💬 Refine now sharpens the Companion too** — Cleaning up a meeting's transcript ("Refine") no longer leaves the Companion cards frozen on the rough live version. It re-runs the Companion over the corrected transcript, so the saved questions and answers improve right along with it. An interrupted pass keeps the previous cards; a successful pass can remove stale questions that disappeared from the clean transcript.
- **🎈 The floating HUD keeps up with a talker** — When someone speaks a long, unbroken stretch, the mini recording HUD used to clip the caption and hide the newest words. It now grows to fit the current line and always shows what's being said right now — resetting to a compact line as soon as there's a pause or a new speaker.
- **🧱 Nothing gets pushed off-screen at the end of a meeting** — With lots of Companion cards, the meeting detail could grow past the window and hide the header and the audio player. The side rail (health, chapters, Companion) now scrolls on its own, so the header, transcript and player stay put no matter how much it holds.
- **🧼 A clean slate for each new recording** — Hitting "New recording" no longer flashes the previous meeting's live summary or Companion cards for a moment before the new session starts — everything resets immediately.
- **💬 The Companion's answers, kept** — The live answer cards the Companion surfaces during a meeting no longer vanish when the recording ends: they're saved with the meeting and shown in the detail's side rail, each one jumping the player to the moment the question was asked. Copy an answer, or clear a card you don't need. "Asked you" pings are kept too, so you can see afterward every time the room turned to you.
- **🎙️ Mute your mic to Portavoz** — A one-tap mute on the recording bar silences *your* channel to Portavoz without touching the call — the meeting keeps hearing you through its own mic, while Portavoz records silence on your side. Handy when a bad mic is feeding garbage into your transcript, or for anything you'd rather not have captured on your channel.
- **✦ Chapters that read like chapters** — A chapter that happened to open on a stray fragment ("E", "TO", a garble) is now labeled by the first real, substantial line instead of the junk — so the chapter rail is scannable even when a stretch started messy.
- **💬 A sharper Companion** — It no longer spends a model call on a garbled caption, and the same question won't show up twice — cleaner cards, less wasted work.
- **🎛️ Choose your capture sources** — New in Settings ▸ Audio: pick which **microphone** to record from (any input device, not just the system default), and choose what Portavoz captures for the other side — **Automatic**, **the meeting app** (record a Zoom/Meet/Teams/browser call directly, no AirPods needed), or **all system audio**. You're no longer tied to using AirPods just to capture a browser call.
- **🧹 No more garbage from a quiet mic** — When you're barely speaking, a far-field mic used to fill your side of the transcript with stray letters and gibberish ("R", "SR", "IT'NAKE THINKE") — which also skewed meeting health and chapters. Portavoz now filters those non-speech fragments out of your channel, live and on refine, so your transcript, talk-time and chapters reflect what you actually said.
- **🔎 The current line stays sharp** — In the lyrics-style player and live captions, the focused line and the one right next to it now stay fully readable; only lines further away fade and blur.
- **💬 Companion keeps every card** — Live answer cards no longer fall off after a few — all of them stay, newest on top, and the panel scrolls. Nothing you might want to glance back at disappears.

## July 13, 2026

- **🎧 Capture the call even on AirPods** — Recording a call on AirPods used to lose the other participants entirely: opening the AirPods mic forces a low-quality Bluetooth mode that silences the system-audio capture. Portavoz now taps the meeting app's audio directly (Zoom, Meet, Teams, Slack, and browser calls) so the whole conversation is captured while your voice keeps coming from the AirPods mic — no need to switch to speakers or lose your mobility. Kicks in automatically when a Bluetooth output is active.
- **🤫 No more invented text on a silent channel** — When a channel captured nothing (an AirPods/Bluetooth output can silently drop the incoming-audio channel), the speech models used to hallucinate phantom lines — a stray "Thank you." or even foreign-script gibberish. Portavoz now detects a digitally-silent channel and skips it, both live and on refine, so a dead channel stays empty instead of filling your transcript with nonsense.
- **🔁 New recording always starts fresh** — After finishing a meeting, tapping "New recording" now actually starts a new one instead of bouncing you back to the meeting you just recorded. The recording session is released the moment it's handed to its detail view.
- **🈺 Re-transcribe in the right language** — If a meeting came out in the wrong language (a quiet or noisy recording can fool auto-detect), the refine button now has a menu: "Re-transcribe in Spanish / English." It forces Whisper to that language on this one meeting, recovering a transcript that came out as gibberish — no need to change any global setting. A pinned transcription language is also honored automatically.
- **🌍 Live translation that waits its turn** — Turning on live translation no longer lets macOS interrupt your meeting with a language-download prompt out of nowhere. If the language pack isn't installed yet, Portavoz shows a small, dismissable "download once" banner instead — the download only starts when you say so, and never steals focus mid-sentence.
- **🧩 Custom structures** — Beyond the five built-in summary shapes, you can now author your own in Settings ▸ Intelligence — name it (a Hangout, a Brainstorm, a Retro), list its sections one per line, add an optional instruction, and it shows up in every meeting's Structure menu. You can also spin a new one up on the spot from that menu. Edit or delete them anytime.
- **🎧 The player, docked** — In a meeting with audio, the player now sits pinned at the bottom of the transcript, always in reach: the transcript fills the space above it and scrolls on its own, so you never scroll the page to hit play or drag the scrubber. Everything fits the window — no more hunting for the controls.
- **🗣️ Pin your spoken language** — A new "Transcription language" setting (Auto-detect · English · Español) stops a quiet or noisy recording from being transcribed in the wrong language — no more English meeting coming out as Cyrillic. Auto-detect stays the default for clear audio.
- **🌐 Summaries in the meeting's language** — The summary now comes out in the language actually spoken (or the one you pinned), not your Mac's UI language — a Spanish meeting no longer returns an English summary.
- **🔇 A heads-up when the other side isn't captured** — If the incoming audio (the other participants) stays silent while you record — often a Bluetooth-output or permission hiccup — Portavoz now nudges you in real time instead of letting you find out afterward. Dismissable, since in-person meetings have no incoming audio.
- **✏️ Rename that's ready to type** — The rename dialog now opens pre-filled with the current title, already selected, so you can type straight over it or tweak it — no more blank field on the second rename.
- **🏷️ One title, not two** — The meeting title no longer shows twice (window bar + header). It lives in the header where you edit it, and the window bar stays out of the way — a little more room for the meeting itself.
- **✦ Findings from your meetings** — Insights now surfaces what your week is quietly telling you: how much time went to meetings that reached no decision, and the topics that keep coming up across meetings (a real recurring name like "Zephyr", not a stray word) — each with a click that jumps you straight to the meeting. Detected on your Mac from your own transcripts; nothing invented.
- **🛠️ Settings no longer crash** — The Settings window had a stray sidebar-collapse button that was misplaced and, worse, could crash Portavoz when toggled. Settings now uses a clean fixed two-pane layout — no collapse button, no crash.
- **📊 Insights that answer "who, and how much"** — Insights now scopes to this week, month or year (with the delta against the last one), and a new "Who you talk with" panel draws a two-tone bar per person — amber is you, violet is them — so you can see at a glance where you dominate and where you mostly listen. A talk-balance tile sums it up across your whole library. All computed on your Mac.
- **👂 Your first listen** — Onboarding now opens by *doing* instead of describing: say one sentence and watch Portavoz transcribe it live, 100% on your Mac, before a single model has downloaded (it uses macOS's built-in on-device recognizer). Those same 10 seconds can become your enrolled voice with one tap — no need to speak twice — and Skip is always one click away.

## July 12, 2026

- **🪞 Your mirror, after each meeting** — Turn it on and, whenever a real conversation wraps (two or more voices, at least five minutes), Portavoz shows a private card with your own numbers next to your usual average: how much you spoke, questions you asked, times you cut in — plus one plain line of what changed ("You listened more than usual. You asked 2 questions."). Measured, not judged; computed on your Mac; off by default.

## July 11, 2026

- **🎙️ Recording, redesigned** — The live recording view now matches the design: a compact top bar (timer, mic level, Translate, Companion, HUD and a red Stop), then a single column where your words are the interface — the lyrics captions fill the space, with the Companion cards and your notes flowing below.
- **🪟 A two-column meeting** — The meeting view now matches the design: your summary, transcript and player fill the left, while meeting health and the ✦ chapters sit in a rail on the right — the whole meeting readable without scrolling past the numbers.
- **✦ Chapters** — Portavoz now finds the turning points in a meeting on its own — a long pause, or a stretch that has run long — and lists them as chapters you can jump to, each labeled with the line that opens it. Found locally from your transcript; nothing invented.
- **🔊 Play only my voice** — A new toggle in the player skips straight through everyone else and plays only your own turns — replay what YOU said in a long meeting without scrubbing. Rides the same skip engine as "Skip silence".
- **🔖 Tabbed summaries** — The meeting summary now has tabs — Summary, then each section (Decisions · 3, Open questions · 1…) with its count, and To-dos · done/total — so a long summary is something you skim by topic instead of scroll. Parsed from the summary itself, in whatever language it's in.
- **🗂️ A library that reads like a timeline** — Meetings in the sidebar now group by when they happened — Today, This week, Last week, Earlier — and the selected one glows in the brand's indigo→violet gradient instead of your system's accent color, matching the rest of Portavoz.
- **⚡ Meeting actions, front and center** — Refine, export and delete moved from the window's top-right corner to a row of round buttons right under the meeting title — where the meeting is, not tucked in the toolbar.
- **🎬 A library that looks the part** — The sidebar now opens with a violet-gradient "New recording" button carrying a live waveform, Import / Ask / Insights as quick chips, a search field with its ⌘K keycap, and a "100% local" line pinned at the bottom — the design system's shelf-of-conversations, brought into the app.
- **📈 Insights, redrawn** — Your stats now open with a live amber waveform and a real week-over-week delta (▲ +3), and the flat bar chart is now a rhythm heatmap: twelve weeks across, weekdays down, each cell brighter the more you met — your meeting life at a glance, computed on your Mac.
- **⚙️ Settings that guide you** — Each settings category now shows a one-line preview of what's inside, the selected one glows indigo→violet, and "Your data" lays your privacy ledger out as four tiles — audio on disk, meetings, 0 B to the network, voices — so the receipts are right there.
- **⌨️ Dictation that shows where it lands** — The dictation strip now names the app your words will go into (a `✎ Notes` chip), shows the settled words in full color while the still-changing tail stays gray, and confirms with "42 words inserted into Notes — nothing was saved" before it fades. You never dictate blind, and it never leaves a trace.
- **🎚️ See who spoke, right from the library** — Every meeting in the sidebar now carries a slim voice-mix bar under its title: colored segments sized by how much each person spoke, your amber always first. The library becomes a shelf of conversations you can size up at a glance — who dominated, where you barely spoke — without opening anything.
- **📊 A menu-bar panel, not just a menu** — Clicking the menu-bar P now opens a real panel: recording status with a live amber waveform, "100% local · 0 B to the network today", one-tap Record / Dictate / Ask, your next meeting with record-on-start, and recents. Everything one click away with the window closed.
- **🅿️ «La P que habla» — the new face of Portavoz** — The app icon is now a Fraunces P whose stem is an amber waveform bar, standing on the brand's slate-and-violet world. The same P, monochrome, lives in your menu bar and adapts to any wallpaper like a native citizen.
- **⚙️ Settings, reorganized** — No more endless scroll: seven categories with a search field, and a new "Your data" pane whose privacy ledger shows the real numbers — audio on your disk, meetings in your database, voices remembered — plus exactly what ever leaves this Mac (only what you send yourself). "100% local" is now one click from its receipts.
- **🎤 Live captions, lyrics-style** — While recording, the newest line reads big and clear; when it's YOUR voice it glows in an amber card. Every speaker's label is a colored pill — the same stable voice colors as everywhere else — and older lines rise, fade and blur away like song lyrics.
- **✦ Suggestions you can tell apart at a glance** — Suggestion chips are now color-coded by their evidence: AI suggestions wear violet with an amber ✦, voice matches wear cyan with a waveform, and consent offers stay neutral — so a suggestion never looks like a button.
- **🌌 Aurora — the brand enters the shell** — In dark mode the app now wears the icon's world: a slate-violet gradient rising in the window, a soft violet glow bleeding under the toolbar, and a deep-glass sidebar. Controlled doses — your content stays neutral, your voices keep the color. And every accent in the app is now consistently indigo, the product's one accent.
- **🎨 The color IS the voice** — Your voice is now always amber — in speaker pills, the transcript, talk-time bars and the player's waveform — and every other participant gets their own stable hue (Marta is violet in every meeting, forever). Who-said-what and who-talked-how-much now read at a glance, by color. First piece of the new Portavoz design system.
- **✨ ⌘K — Ask your week, anywhere** — Press ⌘K over any view: instant results from your meetings while you type, and Enter brings a full on-device answer with citation chips (`↗ meeting · mm:ss`) that jump straight to the moment. Copy the answer with its receipts in Markdown. Same local engine as "Ask your meetings" — nothing leaves your Mac.

- **🔊 Meetings travel with their audio** — "Export meeting file with audio…" packs the recording into the `.portavoz` file: the receiver gets the synced player, waveform and clips as if they had recorded it. Older Portavoz versions still open the file — they just import the text. Tip: run "Compress audio (AAC)" first for a mail-sized file.
- **🎙️ Hold to talk** — Hold your dictation hotkey down, speak, let go: your words are typed the moment you release — the walkie-talkie way. A quick tap still toggles like before; no setting needed.
- **🗑️ Deleted, not gone** — Deleting a meeting now sends it to "Recently deleted" at the bottom of the sidebar: restore it with one click (transcript, summary, audio — everything comes back), or right-click to delete it permanently. The trash empties itself after 30 days.
- **⌨️ Your dictation, your keys** — The dictation hotkey is now yours to choose: click the recorder in Settings, press any combo (⌃⌥⇧⌘ + key), done. Combos without ⌘ or ⌥ are rejected so a bare letter never hijacks your typing.
- **🗄️ Your whole library, in plain files** — One click in Settings exports every meeting as a readable Markdown file (summary, action items, full transcript) into a folder you choose — read, grep and back them up without Portavoz. Your history is never hostage, now literally.
- **🕐 Recent meetings in the menu bar** — Your three latest meetings, one click away from the menu bar icon.
- **💌 Share a meeting as a file** — Export any meeting as a single `.portavoz` file (transcript, speakers, summary, action items and notes — no audio) and send it to anyone with Portavoz: double-click imports it as a new meeting, exactly as recorded. Import the same file twice and you get two independent copies — nothing ever collides.

## July 10, 2026

- **🎚️ Dictation shows it hears you** — The floating dictation strip now has a live mic meter, so you know your voice is landing before the words appear.
- **📊 Insights** — A new dashboard of your meeting life, computed entirely on your Mac: totals and hours recorded, meetings-per-week cadence, your weekly streak, busiest day, the people you meet most, and how your action items are going. One click in the sidebar.
- **🧹 A tidier to-do sidebar** — The To-dos section now folds away (your choice sticks between launches), and checking off one to-do no longer paints its whole meeting's siblings as selected. Clicking a to-do still jumps to its meeting.
- **🔦 Meetings in Spotlight** — Search a meeting title or a phrase someone said right from Spotlight (⌘Space); one click opens the exact meeting. The index is your Mac's local one — nothing leaves the machine.
- **📍 Portavoz in your menu bar** — A glanceable icon that turns into a red dot while recording, with one-click start/stop, dictation, and "Launch at login". Close the window: recording, hotkey and menu keep working. Turn it off in Settings if you like your menu bar lean.
- **🤖 Meetings that file themselves** — Name a Shortcut in Settings and every finished meeting runs it with the full Markdown (summary, action items, transcript) as input: straight to Notes, Mail, Slack — anything Shortcuts reaches. And any automation tool can start a recording by opening `portavoz://record`.
- **⌨️ Dictate anywhere** — Turn it on in Settings and press ⌥⌘D in any app: speak, press it again, and your words are typed right where your cursor is. Same on-device engine as your meetings — your custom vocabulary included — and nothing is ever stored.
- **🎭 Portavoz remembers who sounds like whom** — After you name a speaker, one click remembers their voice; in your next meeting a chip suggests "S1 → Marta?" from the voice alone. Strictly opt-in per person, stored only as an encrypted numeric fingerprint on your Mac (never audio, never synced), forgettable one-by-one or all at once in Settings.
- **🎈 Memory comes back when the work is done** — The big models now unload themselves after idling: the embedded summarizer returned its 2.4 GB two minutes after a summary, Whisper its 1.6 GB after a refine, and the live engines wind down ten minutes after a meeting. Between meetings, Portavoz sits under 200 MB instead of holding gigabytes hostage.
- **🌐 portavoz.app is live** — Portavoz has a home: [portavoz.app](https://portavoz.app), in English and Spanish, with the install command one click away and every performance number reproducible from the repo.
- **✅ Trustworthy refine warnings** — The "refine probably failed" alert no longer fires when the OLD transcript is the broken one (echo-corrupted transcripts claimed more speech than the meeting even lasted). Good refines now pass quietly.
- **🔄 Refine keeps working while you browse** — The quality re-pass now runs per meeting in the background: switch meetings freely and the draft will be waiting when you come back, instead of silently vanishing.
- **🍃 Thin-summary rescue** — When a long meeting produces a suspiciously small summary, a one-click chip offers to retry with the embedded engine. Suggestion only — nothing regenerates on its own.
- **🧠 Smarter built-in brain** — The embedded engine upgrades to Qwen3.5 4B (Apache-2.0, 201 languages): on a real 56-minute meeting it delivered clean Spanish decisions, open questions and 11 owner-tagged action items where the previous model looped and failed. One 3 GB verified download.
- **🎤 Refine no longer steals the room's voice** — With speakers, your mic hears everyone; the quality re-pass was crediting all of it to "Me" (one user showed 52% talk time in a meeting where they barely spoke). Room echo is now detected and dropped, so talk-time stats and "who said what" stay honest.
- **🙏 Fewer phantom "Thank you."s** — Whisper's silence filler is now caught even when background noise breaks its usual rhythm.
- **📋 One action-item list, not three** — Summaries and exports no longer repeat the same action items under different headings.
- **🪞 No more stuttering transcripts** — The live engine's chunk echo ("we added ed a select all all button") is now trimmed as you speak. In a real 56-minute meeting it polluted half the lines; those lines now read clean.
- **🤫 Quiet-mic noise filtered** — A low microphone no longer invents "DDDDD" or "...." caption rows.
- **🃏 Companion cards never overlap** — Long answers scroll in their column instead of painting over the card's footer.
- **👋 Guided first run** — New to Portavoz? A four-step welcome now walks you through permissions, the one-time model download (with a recommendation tuned to your Mac), and optional voice enrollment — so your first recording just works.

## July 9, 2026

- **🧠 Built-in brain** — Summaries with zero installs: pick "Built-in (MLX)" in Settings, download one verified 2.3 GB model, and every summary runs on your Mac's GPU. No Apple Intelligence, no Ollama, nothing ever leaves your machine.
- **🎬 Record from the brief** — One click on "Record this meeting" starts a recording linked to the calendar event: the meeting is born as "2026-07-10 Sprint Demo" — real name, date-prefixed so weekly meetings never collide.
- **⏰ Meeting heads-up** — A floating banner a few minutes before your next calendar meeting: one click starts the linked recording. Configurable in Settings (off / 3 / 5 / 10 minutes); dismiss once, it never nags again.
- **📌 What-to-know, with receipts** — Each brief bullet now cites the meeting it came from (click to jump there), and ungrounded filler ("the meeting will be brief") is filtered out before you see it.
- **🎯 Briefs you can trust** — Related meetings are now ranked by real relevance (hybrid search + threshold) and each one shows WHY it's there ("Mentions: Zephyr, Marta"). Weak matches are dropped instead of shown.
- **✨ Smart titles** — Meetings still named by timestamp get a content-based title suggestion ("QVTL device-ID bug") — one click renames, and titles you wrote are never second-guessed.
- **📅 Prep agenda + briefs** — Today's remaining meetings and tomorrow's, collapsible in the sidebar. Click any of them for its brief: who's coming, related past meetings, what's still open with them, and an on-device "what to know".
- **💬 Ask your meetings** — A chat over everything you've recorded: "what did we agree about the budget?" answered on your Mac, with citations that jump straight to the meeting and moment.
- **🍳 Summaries that fit the meeting** — Standups, 1:1s, planning sessions and interviews each get their own summary structure. Portavoz detects the meeting type and offers it as a one-click chip — or pick any structure from the regenerate menu.
- **✅ To-dos across meetings** — Your open action items from every meeting, right in the sidebar: check them off or click through to their meeting.
- **🧲 Vocabulary that learns** — Portavoz spots recurring names, acronyms and codes in your meetings and suggests them for your vocabulary. Review each one before it lands: fix the spelling if the transcript misheard it, or dismiss it for good.
- **🎈 Compact recording HUD** — Record without the app covering your call: a tiny floating panel with the timer, live captions, mic meter and Stop. Clicks never steal focus from your meeting.
- **📊 Meeting health** — Who talked how much, questions asked, interruptions made, longest monologue — computed entirely on your Mac, right under the summary.
- **🎙️ Live voices, told apart** — Live captions label each remote voice (S1, S2…) as people speak. Two people talking back-to-back are no longer one blurred "Them".
- **🌐 Every speaker keeps their language** — Mixed Spanish/English meetings stay true to each voice in the transcript; summaries still arrive in the language you choose.
- **🤫 No more ghost lines** — Silence no longer invents "Thank you." rows or stray dots in your transcript.

## July 8, 2026

- **🌎 Speaks your language** — Full English/Spanish interface with a live language switch in Settings — no restart needed.
- **📈 Mic level meter** — See how you sound while recording, with a heads-up when your voice is coming in low or far away.
- **🎧 Headphone-proof recording** — Switching audio output mid-meeting (speakers → AirPods) no longer silences the other side of the recording.
- **📋 Copy summary anywhere** — One click copies the summary as plain text, Markdown, or Slack-ready formatting.
- **🎛️ Choose your engine per meeting** — Regenerate any summary with Apple on-device or Ollama, in Spanish or English, without touching your default.
- **💾 Whisper, your size** — A compact 626 MB transcription model for low-disk Macs, with clear model management in Settings.
- **📖 Denser transcript** — Roughly twice the lines per screen, so you read meetings instead of scrolling them.

## July 7, 2026

- **🦙 100% local summaries, no Apple Intelligence required** — Ollama as a first-class summary engine, plus "Recommended for your Mac" advice based on your hardware.
- **🎵 Listen back like lyrics** — A synced player where the transcript scrolls like Spotify lyrics; click any line to jump the audio there.
- **✂️ Clips** — Mark in/out on the waveform and export any moment as audio in under 2 seconds.
- **🌊 Audio, first class** — Channel-colored waveform (you vs. them), skip-silence playback, one-click AAC compression, and drag-and-drop import of external recordings.
- **✍️ Co-authoring notes** — Jot quick notes while the meeting happens; the final summary expands them with facts and marks them as yours (▸).
- **🤝 Live Companion** — Opt-in cards that answer factual questions the room just asked — and a ping when someone says your name. On-device by default; bring your own key if you want a bigger model.
- **🗣️ One-click refine** — Re-transcribe any meeting at maximum quality (Whisper), presented as a draft you compare and approve — never applied behind your back.
- **🧠 Smart summary cache** — Regenerating in another language translates the summary you already have instead of re-summarizing from scratch.
- **📚 Custom vocabulary** — Teach Portavoz your project names and jargon so transcripts and summaries get them right.
- **🌍 Live translated captions** — Follow an English meeting with Spanish captions (or the other way around) while people talk.
- **🏷️ Names, suggested** — Speaker names proposed from your calendar attendees and transcript evidence — applied with one click, never invented.
- **🔐 Your voice, enrolled** — Recognizes you even through a room microphone. Encrypted on device, never synced, deletable in one action.
- **🤖 Ask your meetings** — A local MCP server and on-device RAG chat, so your AI tools can answer "what did I agree to yesterday?".
- **📤 Export everywhere** — Markdown, PDF, secret Gist — and action items that become GitHub or Linear issues.
- **🔎 Search everything** — Full-text search across all your meetings.
- **🛟 Crash-safe recordings** — A force-quit at minute 30 loses at most one second of audio.
- **🔇 Echo cancellation** — On speakers, remote voices no longer leak into your mic as a phantom "Me".
- **📁 Your recordings, your folder** — Choose where audio lives; existing recordings migrate safely.

## July 6, 2026

- **🎬 The foundation** — Dual-channel capture (your mic and the meeting's audio, never mixed), live transcription in under a second, and on-device speaker separation: who-said-what where *your* words are yours by hardware truth. Everything on your Mac — audio never leaves it.
