# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.6.6] - 2026-12-18

### Added

- Quick Question: press Option-Shift-Space in any app to open a small field, type a question and press Return to start a debate with your chosen participants. The shortcut can be changed or turned off in Settings ▸ General.
- "Ask the Council" action in the Shortcuts app.
- Past debates are searchable in Spotlight (title, question and verdict); choosing a result opens the debate. Deleting a debate removes it from Spotlight.

### Changed

- Saving or renaming a saved council with a name that is already used no longer closes the sheet or replaces silently: the sheet stays open with a message, and replacing asks for confirmation.
- Settings sidebar rows follow the sidebar icon size chosen in System Settings.
- Correct plural forms for answers, models, characters and roles in every interface language.
- The app is built in Swift 6 language mode and uses the Observation framework; the engine is type-checked with TypeScript 7.

## [0.6.5] - 2026-12-11

### Added

- Saved councils: save the current participants, roles, judge, web search and rounds under a name from the new "Councils" menu in the composer, then apply, rename or delete them in one click. Models that are unavailable at that moment are skipped.
- Pin to Top: pin a debate from its context menu ("Pin to Top" / "Unpin"); pinned debates stay in a "Pinned" section at the top of the sidebar.
- Images attached to a question are now sent to Claude too, not only to the other models.

### Changed

- Plural forms are now correct in every interface language for rounds, voices, fallbacks and model families.
- When an in-app update fails its signature check, the system error code and the signature requirement are written to the system log (Console), so the cause can be found.
- Stricter Swift concurrency checking, with no warnings.

## [0.6.4] - 2026-12-09

### Added

- "Connect OpenRouter": one-click sign-in in the browser (OAuth PKCE); the key is saved in the Keychain, nothing to copy.
- Gemma as a second free OpenRouter voice, so a single OpenRouter connection is enough for a council.
- First-run guide, Claude step: copyable install and sign-in commands, "Open Terminal" and an automatic re-check when you come back to the app.

### Changed

- License: Functional Source License 1.1 (FSL-1.1-ALv2) from this version; earlier versions were MIT.

## [0.6.3] - 2026-12-08

### Added
- Six new interface languages: Spanish, French, German, Brazilian Portuguese, Simplified Chinese and Japanese. Pick one in Settings ▸ General, or let Krites follow the system. Languages Krites does not support now fall back to English.
- Update notes window, like most Mac apps: the full release notes in a scrollable box, with Skip This Version, Later and Install Update. Clicking the update button in the sidebar opens it first.

### Changed
- The update status in the sidebar has its own full-width row above Settings, with a progress bar and percentage while downloading.
- Each model keeps the same answer letter across follow-up questions, and the verdict shows the right names in every turn.
- Buttons in Settings, Models and the welcome guide follow the app's own style; About has a link to the website.
- Translations moved to a String Catalog; CONTRIBUTING explains how to add a language.

### Fixed
- The live debate no longer jumps or shows an empty area when a phase ends, and a running follow-up opened from the history starts at the bottom.
- A round a model skipped is recognized from a flag the engine now saves, not from the error text.

## [0.6.2] - 2026-12-07

### Changed
- Refined logo: the blue imprint now follows the waves of the wax seal and has a hollow center.

## [0.6.1] - 2026-12-06

### Changed
- New app icon and logo for Krites: an orange wax seal with a blue imprint, the verdict that closes the debate. It follows the system Dark, Clear and Tinted icon styles.

## [0.6.0] - 2026-12-06

### Changed
- Conclave is now **Krites** (Greek for "judge"). The repository moved to `krites-mac/Krites` and the downloads are `Krites-<version>-apple-silicon.dmg` and `Krites-<version>-intel.dmg`.
- Your history, settings and API keys carry over: the data folder moves from `~/Library/Application Support/Conclave/` to `~/Library/Application Support/Krites/` at the first launch.

### Upgrading from Conclave
- Conclave 0.5.x cannot update itself to Krites: download Krites once from the Releases page, drag it to Applications and delete `Conclave.app`. If "Open at login" was on, turn it on again in Settings.

## [0.5.16] - 2026-12-06

### Added
- Native Share button in the toolbar and the File menu.
- Formulas written in LaTeX are typeset natively, with a Unicode fallback.
- The onboarding guide opens at the API keys step when Claude is ready but no key is set.
- Settings show a note when the saved model selection is waiting for an engine restart.

### Changed
- The new-discussion button, the search field and the buttons in Settings, onboarding and the verdict use the native Liquid Glass capsule style.
- Open sheets are closed when the app quits.

### Fixed
- The text now follows the streaming answer while the view is pinned to the bottom.
- The saved web search choice for follow-up questions is kept when switching discussion and when verifying points.
- The judge's sources section is merged correctly, oversized URLs are capped and domains without a scheme are checked.
- A corrupted list of models in a saved discussion no longer prevents it from loading.

## [0.5.15] - 2026-12-06

### Added
- "Check These Points" under the verdict's list of points to verify: it prepares the follow-up question in the same discussion, ready for you to review and send.
- The web research card now shows what the search is doing: queries, opened pages and sources found.
- Research sources are numbered; a link or source number in the verdict that is not in the research notes is marked, and the verdict lists the sources.

### Changed
- New app icon and logo.
- The "changes" and "confidence" lines that models write at the end of their answers now read as sentences.

## [0.5.14] - 2026-12-03

### Changed
- Participant pills: selected ones have a stronger accent fill; unselected ones are empty with a monochrome provider icon, so they no longer look already chosen.

### Fixed
- The "Search the web" switch ignored mouse clicks (since 0.5.13): the capsule outline was swallowing them. Decorative outlines no longer take clicks anywhere in the app.
- In a narrow window the welcome headline wraps instead of being truncated.
- Selecting a participant no longer widens its pill or moves the others.
- The composer no longer jumps when the web search note appears or disappears (for example when selecting Claude); with Claude taking part, the line now says who does the search.

## [0.5.13] - 2026-12-03

### Changed
- New look: blue accent, soft wave backgrounds in light and dark, a solid "New Discussion" button, a search field with its shortcut, and a labelled Settings button in the sidebar.
- The composer shows each model's provider icon on its chip; debate, judge, roles and web search sit in capsules below it.
- In a discussion, the follow-up field, attachment and send button share one row; status colors are more vivid.

### Fixed
- No more band of a different color at the top of the Settings sidebar.
- The search field keeps its height when you click it.

## [0.5.12] - 2026-12-02

### Changed
- A new version found at launch is announced in the sidebar, next to the Settings gear ("Update to x.y.z", with a dismiss button), instead of a window. The progress bar, Restart to Update and the "installs when finished" state use the same spot.
- Releases are now published by CI from the DMGs it builds on main: about 3 minutes instead of 9.

## [0.5.11] - 2026-12-02

### Changed
- The history list has a "Recents" heading so it reads as a list of discussions.
- Settings: the sidebar search field is gone (there are only four pages).

## [0.5.10] - 2026-12-02

### Added
- In-app updates download in the background with a progress bar at the bottom of the sidebar (with a cancel button); nothing is installed until you choose Restart to Update. When the sidebar is hidden, a toolbar icon shows the update status.
- Discussion history supports multiple selection (⌘-click, ⇧-click) and deleting several discussions at once.
- The verdict explains the ↻ mark and has an Export button.

### Changed
- The follow-up composer matches the first one: options under the box, attach and send inside it.
- Settings: tighter margins and a clearer key-guide panel; Fine is now Close.
- Web search with Claude only enables the web tools, as the README now says.

## [0.5.9] - 2026-11-29

### Changed
- The verdict shows model names instead of the anonymous letters A, B, C, on screen and when you copy, share or export it. The judge still sees only letters.

## [0.5.8] - 2026-11-28

### Added
- First-launch guide: a three-step sheet that checks Claude Code, lets you paste and test a free Gemini or Groq key, and fills the composer with a sample question. Skip hides it for good; Help ▸ Getting Started Guide reopens it.
- The verdict header names the judge that actually wrote the verdict, including a fallback judge.
- A clear message when Claude Code asks for separate credits for programmatic use.

### Changed
- The center dot of the logo is now teal instead of gold, so it stands out from the inner c (app and icon).
- Sidebar rows follow the sidebar icon size chosen in System Settings.
- Export lives only in the toolbar and the File menu.

### Fixed
- Quitting from the Dock or at logout works while the first-launch guide is open.
- Cmd-Q cancels an update that is still being prepared instead of being refused.
- Truncated answers are detected from the provider's stop reason, not from the text.
- Renaming keeps what you typed when Rename is chosen again on the same row.

## [0.5.7] - 2026-11-28

### Added
- Rename a discussion from the sidebar (right-click, double-click, Return or File ▸ Rename…); the new title survives
  restarts and later verdicts.
- The composer says who runs the web search when Claude is neither a voice nor the judge.
- `npm run eval`: an offline bench that compares the council's verdict with the best single answer (runs on a mock in CI;
  real providers only on request, never Claude).

### Changed
- Steadier composer: the time estimate has its own line, and live progress shows "N writing · M of T done".
- Better text contrast: links, secondary hints and timestamps now reach at least 4.5:1 in light and dark mode.
- Time spent waiting in a provider's queue no longer counts against the judge or a quick answer (up to 2 minutes).
- Settings read and write the Keychain off the main thread; key and model tests use a session without disk cache.
- Model self-references are masked more precisely, and later turns fence off quoted model text.
- CI actions are pinned to commit SHAs.

### Fixed
- A model selection saved while a restart was postponed could be overwritten by the model check.
- Deleting a discussion is atomic; late attachments can no longer leave orphaned rows.
- A Claude request cancelled before starting no longer launches `claude`.
- Closing Settings or quitting while keys are being saved no longer loses the write.

## [0.5.6] - 2026-11-22

### Changed
- A member that is already writing when its time is up may finish as long as it keeps sending text (safety cap 3
  minutes, 4 for the judge and quick answers); the straggler rule follows the same logic.
- Web research uses Claude only when Claude is one of the voices or the chosen judge; otherwise GPT-OSS on Groq.
- Attachments and the research dossier are fenced off in the prompts, so a document cannot imitate the debate's own
  structure; the judge now knows each member's role, skipped rounds and truncated answers, and models' self-references
  are masked to keep answers anonymous.
- Changing the interface language restarts the app only after the old instance has quit, asking first during a debate.

### Fixed
- The live debate view no longer freezes for seconds or minutes on macOS 26 while the engine keeps going.
- Quitting no longer waits forever for a stuck engine (3 seconds, then it is stopped together with any `claude` process).
- Scanned PDFs are read one page at a time, with much lower peak memory.
- Keychain access can no longer hang the app indefinitely.
- Follow-up turns show their own duration.

## [0.5.5] - 2026-11-21

### Added
- A "Roles" menu next to Rounds and Judge (with at least one round) to make a member the devil's advocate or the
  fact-checker, also reachable from the keyboard and with VoiceOver actions on each participant.
- When the judge is also one of the voices, the verdict says so ("also took part in the debate"); otherwise the
  judge is told truthfully whether it took part.

### Changed
- Every member now knows which answer is its own in the critique, revision and final rounds, and critiques are
  labelled by their author, so "answer the critiques about you" works as intended.
- Answers reach the judge in letter order, and backup judges that did not take part come first.
- At most 3 requests in flight per provider key, a 4-minute cap on the verdict phase (at most 4 judges), and images
  only in the opening answers and to the judge: fewer rate-limit errors on free plans.
- Status, warning and error text is darker in light mode and meets the 4.5:1 contrast ratio, with an even stronger
  variant under Increase Contrast. Selected participants show a check mark and an accent border.
- Without any API key, Settings now open on the API Keys pane.

### Fixed
- Engine responses (questions, verdicts, attachments) are no longer stored in the system HTTP cache; the old cache
  is cleared once.
- Live debates use a separate connection pool, so API calls are never stuck behind open streams; a live view that
  receives nothing for 15 seconds rechecks the debate and catches up.
- The header duration no longer includes follow-up questions (old discussions are corrected too).
- The language of the verdict is detected more reliably (Portuguese and Dutch added; uncertain cases fall back to
  the question's language rule instead of a wrong guess).
- A slow member is no longer cut from a round when the others failed quickly, nor while it waits for a free slot
  with its provider.

## [0.5.4] - 2026-11-21

### Changed
- New logo and app icon: a c within a c around a gold dot, the council's voices around the verdict, in the app's
  warm palette. The icon fills the square like Apple's own icons and has proper dark and tinted variants.

## [0.5.3] - 2026-11-20

### Added
- Answers and the verdict now stream in while the models write them, with a "Writing…" note under the card.
- Errors say what happened and what to do (busy service, exhausted quota, rejected key, network, retired model,
  interrupted answer, too long…), in the interface language. The provider's original message stays in the tooltip.

### Changed
- Faster startup: the engine starts while the window is being built and the keychain is read off the main thread
  (on an older Intel Mac the window is ready about 1.5 s sooner).
- The sidebar reacts faster to the pointer: hovering a row no longer redraws the whole list. Resizing the window is
  lighter too.
- A Gemini per-minute limit is no longer reported as an exhausted quota: the app waits and tries again.

### Fixed
- Reopening a discussion brings back the exact reading position (it was off by the toolbar height).
- The last rows of the history no longer slide under the settings button.
- In-app updates: the swap is undone if another copy of the app starts at that moment, and leftover temporary files
  are cleaned up after quitting during a download or after a crash.
- Image retries: Qwen keeps receiving images after an output-limit error, and a request that is too long because of
  its text is no longer retried without images for nothing.

## [0.5.2] - 2026-11-18

### Fixed
- The verdict and the discussion title are written in the language of the question: with Gemini as judge, an
  Italian question could get an English verdict.

## [0.5.1] - 2026-11-18

### Added
- Roles are shown next to each participant in the discussion header and on the critique cards, and "Relaunch the
  council" keeps the roles of the discussion.
- Qwen 3.8 27B on Groq now receives attached images as real images (up to 3 per request), like Gemini.
- Accessibility: VoiceOver reads each answer card as one item, a "Phases" rotor jumps between phases, and a
  finished answer is announced once. "Increase contrast" and "Reduce transparency" make the sidebar opaque and
  secondary text darker.
- Reopening a discussion brings you back to where you were reading.

### Changed
- The default OpenRouter voice is now Nemotron: OpenRouter no longer offers DeepSeek for free. Saved DeepSeek
  voices are kept and the app explains that they need a paid model.
- Cerebras is shown as credits-only: it no longer has a permanent free plan.
- Follow-up questions no longer resend the images of every earlier turn.
- The keychain is read once per launch instead of twice (about 0.7 s faster startup on an older Intel Mac).

### Fixed
- In-app updates: the disk image is unmounted even if the first attempt fails, temporary files are removed when
  quitting during a download, Cancel during "Verifying…" stops at once, the swap waits for a second running copy
  of the app, and an update postponed by cancelling the quit is installed at the next quit instead of being lost.
- Groq: Qwen no longer skips rounds when it hits the per-minute output token limit.
- Attached photos and charts without recognizable text are accepted when a picture can be sent.
- The new app's signature is checked again right before an update replaces the old one.

## [0.5.0] - 2026-11-17

### Added
- Assignable roles: right-click a participant in the composer to make it the devil's advocate or the fact-checker
  in the critique round.
- Attached images are now sent to Gemini as real images (downscaled), not only as recognized text. Other models
  keep receiving the recognized text.
- Updates are checked at every launch.

### Fixed
- Sidebar: a discussion started from outside the app now leaves the "in progress" state on its own, and the list
  scrolls to the top when a new discussion arrives.

## [0.4.1] - 2026-11-16

### Changed
- No changes to the app: this release checks that version 0.4.0 updates itself with "Install and Relaunch".

## [0.4.0] - 2026-11-16

### Added
- Updates install from inside the app: "Install and Relaunch" downloads the release for your Mac, checks its
  checksum and code signature, then quits and reopens the app on the new version. If a discussion is in
  progress it can wait until it finishes; if anything fails, the download page is offered as before.
- Print and export discussions as PDF from the File menu.

### Fixed
- Quitting with unsaved changes in Settings now asks whether to save them.
- Debate phase cards use the full width, and the timeline line stops at phases still in progress.
- Table columns in answers are sized from the real width of their words and lines.
- The engine error page shows the end of the log as a left-aligned code block.

## [0.3.1] - 2026-11-15

### Changed
- Warmer, more modern look: warm paper background in light mode and warm graphite in dark mode, warm sidebars
  (main window and Settings) and a soft warm selection instead of blue.
- History is a single list, without "Today", "Yesterday" and other date groups, and without the old
  "Follow-up" label.
- New start-screen lines about the council, depending on the time of day.
- Folding sections ("Detailed instructions", "Show the models") open by clicking their title, not only the arrow.
- Release notes come from this changelog.

### Fixed
- The update notice no longer shows raw GitHub text ("Full Changelog" links, Markdown symbols).

## [0.3.0] - 2026-11-15 — Beta 3

### Added
- "The debate at a glance" below the verdict: what the models agree on, errors found during the debate and
  disagreements left open.

### Changed
- API Keys settings rebuilt: one row per provider with its status in words; opening a row shows three numbered
  steps (open the provider's site, paste the key, check it). Detailed instructions stay folded away.
- Settings window title follows the open pane; no repeated page titles.
- Visual review for macOS 26: no white band under the toolbar (content now scrolls beneath it), composer and
  follow-up controls wrap cleanly in narrow windows, round numbers in the debate timeline, clearer Markdown
  headings, tables and code, branded engine start and error page, theme picker with labels, more readable
  accent in dark mode.

### Fixed
- "Search the web" no longer looks switched on when no model can search.
- The question is shown once in the debate header until the judge writes a title.
- Sidebar no longer shows the blue system selection on the first click.

## [0.2.1] - 2026-11-14

### Changed
- Separate downloads for Apple Silicon (~44 MB) and Intel (~47 MB) instead of one universal DMG (~89 MB):
  the bundled Node.js runtime is almost all of the app, so each Mac now downloads only its own.
  Installed app size is halved too.
- Faster launch: the engine starts while the window is being built and no longer waits for the login
  shell to report its `PATH` (read once, then refreshed in the background). The app is ready about
  0.6–0.8 s sooner on a 2014 Intel Mac.

## [0.2.0] - 2026-11-14 — Beta 2

### Added
- Continue the conversation in the same debate after the verdict: quick answer from the judge or another
  model, or call the council again. Replaces "Follow up" debates.
- Structured verdict: short answer first, reliability rating, "where they disagree" table, what to verify.
- Attachments (PDF, text, images) with text extracted on the Mac (PDFKit, Vision OCR).
- Optional web search before the debate (Claude Code or GPT-OSS on Groq).
- Fast / Standard / Deep presets with a time estimate; character counter for long questions.
- Settings ask before discarding unsaved changes.

### Changed
- Sharper debate prompts: answer first, change position only for better arguments, treat pasted text as data.
- Repository renamed to `conclave-mac/Conclave`.

### Fixed
- Live updates no longer go silent while a slow judge is writing (SSE keep-alive).
- The verdict appears as soon as a live debate ends, and the follow-up field stays editable.
- Follow-up turns that fail without a final event are closed instead of staying "in progress";
  web search skips Claude when it is unavailable.

## [0.1.0] - 2026-11-11 — Beta 1

First public release: a **beta, work in progress**. Expect rough edges and changes between
versions.

### Added

- Debates in rounds between up to 10 models: independent answers, anonymous cross-critique with a
  randomly chosen devil's advocate, revision, final position (0–3 rounds), then a verdict by a
  judge of your choice. Round 3 is skipped when nobody changes position.
- Judge fallback: if the chosen judge fails, Claude and then the other participants are tried.
- Short debate titles written by the judge; follow-up questions on a finished debate.
- One voice per model family with an automatic fallback chain: slow, rate-limited or retired
  variants are replaced by the next one, and the variant that answers is preferred afterwards.
- Startup health check that replaces models retired by the provider with the best catalog match
  and saves the choice; results cached for 12 hours.
- Providers: Claude through the official Claude Code CLI (existing subscription) and any
  OpenAI-compatible API (Gemini, Groq, OpenRouter, Mistral, Cerebras, OpenAI).
- Native macOS interface (AppKit + SwiftUI): sidebar history with search (case- and
  accent-insensitive), live debate view that follows the rounds, Markdown renderer with tables,
  Markdown export, text zoom, light/dark/system theme, Italian and English localization, open at
  login and menu bar extra.
- Debates left running in the background keep being tracked, with notification and Dock badge.
- Weekly update check against GitHub Releases (opt-out, never installs anything).
- macOS 26 app icon built with Icon Composer.
- Universal app (Apple Silicon + Intel) with Node 24 bundled, distributed as a DMG with SHA-256
  checksums.
- Engine stress suite (`npm run test:chaos`) with a mock provider: blocked, slow, rate-limited,
  failing, empty, oversized and retired models, cancellation and hostile input.

### Security

- API keys stored in the macOS Keychain and passed to the engine on standard input.

### Known issues

- The app is not notarized: the first launch needs "Open Anyway" in System Settings ▸ Privacy &
  Security.
- Without an Apple Developer Team ID, macOS asks once for your login password to read the API keys
  after each update (choose "Always Allow").
- Local engine bound to `127.0.0.1`, `Host` header check, per-session bearer token.
- Secrets masked in provider errors and in `server.log`.
- Data folder `0700`, files `0600`; atomic writes for settings and health cache.
- Claude CLI run without tools, MCP servers or user settings, and stopped on shutdown.

[Unreleased]: https://github.com/krites-mac/Krites/compare/v0.6.6...HEAD
[0.6.6]: https://github.com/krites-mac/Krites/releases/tag/v0.6.6
[0.6.5]: https://github.com/krites-mac/Krites/releases/tag/v0.6.5
[0.6.4]: https://github.com/krites-mac/Krites/releases/tag/v0.6.4
