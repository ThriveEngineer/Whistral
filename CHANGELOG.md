# Changelog

All notable changes to Whistral are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.7.1] - 2026-12-01

### Fixed

- **Model switches now load the newly selected model** — the modelID sink routed
  by re-reading `settings.modelID`, which still held the old value when the sink
  fired, so Voxtral→Voz sent the `voz:` ID to the sidecar and Voz→Voxtral never
  loaded Voxtral. The sink now routes by the emitted modelID. Additionally, the
  sidecar engine now ignores scheme-prefixed model IDs with a log-only message
  instead of surfacing a hard error state, so a misroute can never break
  dictation.

## [0.7.0] - 2026-12-01

### Added

- **Voice formatting commands in all 13 supported languages** — "new paragraph",
  "comma", "make it bold", etc. now work in Spanish, French, Italian, Portuguese,
  Dutch, Arabic, Korean, Japanese, Russian, Chinese, and Turkish, in addition to
  English and German. 11 new golden tests (46 total, all passing).
- **"What's new" sheet after updates** — on the first launch after updating
  to a new version, a short sheet highlights the release's key changes. It is
  purely informational, shown once per version, and skipped on the very first
  launch (where the onboarding flow covers it).
- **Searchable dictation history** — the in-memory list of recent transcripts
  (capped at 10) is now a persisted history of the last 100 transcripts, saved
  to UserDefaults as JSON and restored across launches. A new "Search
  Transcripts…" item in the menu bar opens a window with a live-searchable list
  of all 100 entries; clicking a row copies it to the clipboard. The existing
  "Recent Transcripts" submenu still shows the latest 10 as quick-copy
  shortcuts.
- **Opt-in idle model unload** — new setting in Settings → Engine, "Unload
  speech model after idle" (Off by default; 5/10/15/30/60 min). When no
  dictation has happened for the chosen time, the speech model is unloaded
  from GPU/RAM (~4 GB freed on the Voxtral sidecar); the next hotkey press
  reloads it automatically (~1 s from the local cache). Works for both the
  MLX sidecar (new `unload` engine command) and the on-device Voz engine.

## [0.6.1] - 2026-12-01

### Performance

- **14× faster text post-processing** — all `NSRegularExpression` patterns in
  the voice-command / snippet / polish pipeline are now pre-compiled once at
  startup instead of being recompiled on every transcript (~109 compilations
  eliminated per dictation). Measured: 28 ms → 2 ms for a 5000-character
  transcript on the main thread.
- **Sidecar stdout reader is now event-driven** (`readabilityHandler`) instead
  of busy-spinning on `availableData`; line splitting uses a cursor instead of
  O(n²) buffer removal.
- **Engine decode loop uses blocking queue waits** (`queue.get(timeout=…)`)
  instead of `time.sleep(0.01)` polling — removes up to 10 ms of per-cycle
  latency and eliminates a 100 Hz busy-wait on the MLX worker thread.
- **Fixed `mx.clear_cache()` never firing during streaming** — it used the
  per-call loop index instead of the global token count, so the Metal
  allocator cache was never cleared across long sessions.
- **Dropped redundant per-event `stdout.flush()`** in the engine (the process
  already runs unbuffered with `-u`).
- **Permission polling moved off the main run loop** to a background queue.

## [0.6.0] - 2026-12-01

### Added

- **Voice formatting commands** — say "new paragraph", "bullet list", "comma",
  "question mark", "make it bold", etc. while dictating and they are converted
  to formatting before insertion. English and German commands supported
  ("neuer Absatz", "Komma", "Fragezeichen", "fett", …). Bold/italic use
  markdown `**…**` / `*…*`, which renders in apps that support markdown.
- **Snippets / text expansion** — define abbreviation → expansion pairs in
  Settings → Text (e.g. "sig" → your full signature). Whole-word, case-insensitive
  matching with case preservation ("SIG" → ALL CAPS, "Sig" → Title Case).
  Snippets are persisted and applied after transcription, before insertion.
- **Automatic text polish** — rule-based cleanup on every transcript: collapses
  double spaces, fixes spacing around punctuation, capitalizes sentence starts.
  URLs, emails, decimals, and hyphenated compounds are preserved.
- **New "Text" tab in Settings** with toggles for voice commands and snippets,
  plus a full snippet editor (add / edit / delete).

### Changed

- Final transcripts now pass through a post-processing pipeline (snippets →
  voice commands → polish) in `deliverText()`, after optional LLM Smart
  Correction.

### Performance

- **Reduced idle memory:** the `AVAudioEngine` is now created lazily on
  dictation start and released on stop; Foundation Model corrector sessions are
  cleared when returning to idle (re-warmed on next dictation); the water-glow
  HUD releases its view when hidden; permission polling backs off from 1 s to
  5 s once all permissions are granted.
- **Reduced in-use overhead:** audio level metering uses vDSP instead of
  per-sample Swift loops; HUD level updates are throttled to ~30 fps; the
  sidecar stdout read buffer is capped at 1 MB to prevent unbounded growth.

## [0.5.0] - 2026-11-23

### Added

- **Voz by Desert Ant Labs as a fully integrated speech model** — selectable
  in Settings → Engine → Model. Runs in-process on the Apple Neural Engine via
  Core ML (official `desert-ant-core` Swift package), with live streaming
  partials, ~337 MB one-time download, 25 languages.
- **New engine abstraction** (`SpeechEngine` protocol): the Python/MLX sidecar
  (Voxtral) and the on-device Core ML engine (Voz) are routed by the selected
  model ID.

### Changed

- **Default speech model is now Voz (Neural Engine)** for new installs and
  users who never picked a model. Existing users keep their saved choice;
  Voxtral Mini 4B Realtime (6-bit / BF16) remains available in the picker.
- Onboarding window content is scrollable and larger, so the Continue button
  is always visible; onboarding copy reflects the selectable models.

### Fixed

- Model IDs belonging to another engine (e.g. `voz:…`) can no longer be sent
  to the Hugging Face loader of the sidecar engine.
- In-process engines now load their model on a fresh app launch.


## [0.4.0] - 2026-11-21

### Added

- **Fluid bottom-edge activation glow:** A subtle ripple in the system accent
  color appears when voice detection starts.

### Changed

- **Default dictation shortcut is now `Fn` (Function / Globe key).**
- Onboarding requests Accessibility and Input Monitoring access and explains
  their separate roles. Whistral monitors both permissions and re-arms the
  global shortcut when access is granted.

### Fixed

- **Fn shortcut detection:** Track the Fn modifier even when macOS reports a
  different key code for its `flagsChanged` event.

## [0.3.6] - 2026-11-21

### Fixed

- **Global shortcut permission detection:** Explicitly request and monitor
  Input Monitoring access, which macOS requires to observe global keyboard
  events. Accessibility remains a separate permission needed for text
  insertion.

## [0.3.5] - 2026-11-21

### Added

- **Automatic Accessibility permission request:** macOS now displays its
  Accessibility permission prompt when onboarding reaches the permissions step,
  or when an existing installation launches without access. Settings explain
  that this permission is needed for the global shortcut and text insertion.

## [0.3.4] - 2026-11-21

### Fixed

- **Fn shortcut detection:** Track the Fn modifier state even when macOS reports
  it on a `flagsChanged` event with a different key code, while allowing
  unrelated modifier events to pass through.

## [0.3.3] - 2026-11-21

### Changed

- **Default dictation shortcut is now `Fn` (Function / Globe key):**
  Switched the default shortcut from ⌥Space to the native `Fn` key, mirroring
  macOS dictation. Full support for capturing standalone `Fn` and modifier
  events in `flagsChanged`, with automated migration for existing installs.

## [0.3.2] - 2026-11-21

### Added

- **Fluid bottom-edge activation glow:** When voice detection starts, a subtle,
  water-like ripple in the user's macOS system accent color emerges from the
  bottom edge of the screen (80% opacity at bottom, fading smoothly to 0%
  above), waving gently for 3 seconds before dissolving. Fully non-interactive
  (`ignoresMouseEvents`) so it never blocks clicks or interaction with the Dock.

## [0.3.1] - 2026-11-20

### Changed

- **Dictation HUD redesigned as a compact bottom-centre pill.** The overlay
  now appears at the horizontal centre of the screen, just above the Dock,
  instead of near the mouse cursor. It shows only a waveform (while
  listening) or a spinner + broom icon (while processing) — no text, no
  labels, no Esc hint. The pill auto-sizes to its content via a `Capsule`
  background and `fittingSize` layout.

### Changed

- The App Sandbox is now disabled (project setting) and the hardened-runtime
  build declares the `com.apple.security.device.audio-input` entitlement, so
  the Python sidecar can bootstrap its virtual environment unimpeded and
  macOS actually offers the microphone permission prompt. The app still
  requests only microphone and Accessibility permissions, and all audio and
  text processing stays on-device; what this fixes on top of 0.1.0 is engine
  startup at first launch, which could fail under the sandboxed Python stub.
- The app icon is now built with the Icon Composer pipeline
  (`AppIcon.icon`), replacing the older static `AppIcon.appiconset`, and
  carries author-level appearance variants: a flat seven-bar waveform on a
  dark background shared by light and dark appearance, plus a tinted variant
  that renders the bars as monochrome glyphs.
- Interface copy polish: error messages and action labels were reworked to
  state what happened and what to do next, and the status-item recovery
  action is now reachable as "Show Whistral in Menu Bar" when macOS has
  hidden the icon.
- `MARKETING_VERSION` is aligned to 0.1.0, matching the release branding and
  the CI tagging guard.

### Fixed

- **Engine robustness.** All MLX work — model loads, streaming sessions, and
  file transcription — now runs on a single dedicated worker thread, keeping
  MLX's thread-local GPU streams consistent and the command reader responsive
  (a second `load` during a live session queues behind it instead of wedging
  the engine). Cancellation now also interrupts a flush in progress, and
  every `final`/`cancelled` event echoes its session token so a stale event
  can no longer be mistaken for the current session's result.
- **Microphone prompt never appeared.** Under Hardened Runtime, macOS silently
  suppresses the microphone permission prompt unless the binary declares the
  `com.apple.security.device.audio-input` entitlement — first launch looked
  permanently denied with no prompt and no entry in the Microphone privacy
  pane. The entitlement is now part of the build and the prompt fires on
  first dictation.
- **Hotkey swallowed Space system-wide.** The global-hotkey event tap
  consumed every Space key-up regardless of state, making the Space bar dead
  in other apps and breaking ⌘Space (Spotlight) while Whistral ran. Key-up
  events are now consumed only when the hotkey was actually armed by a
  matched key-down, and a stalled tap recovers itself after one second.
- **The menu bar icon never appeared.** In the SwiftUI app lifecycle the
  app's `delegate` is a SwiftUI proxy, so the status-item installer's cast
  to the app's AppDelegate failed silently and the icon (the app's only
  mouse-accessible surface) was never created. The installer now receives
  the AppDelegate directly instead of digging it out of `NSApp.delegate`.

## [0.3.0] — 2026-11-20

### Added

- **In-App Update Checker:** Background check for new releases via GitHub Releases API, with an update download button appearing in the menu bar and Settings window (banner & About tab).
- **Deepened Multilingual Self-Correction & Cross-Sentence Resolution:** Expanded speech slip recognition across 13 languages (English, German, Spanish, French, Italian, Portuguese, Arabic, Dutch, Korean, Japanese, Russian, Chinese, Turkish) with cross-sentence context resolution (dates, names, reasons).
- **Intent Preservation Safeguards:** Dedicated rules ensuring genuine apologies, additive statements, and intentional contrasts are strictly preserved and never accidentally stripped.

### Changed

- **Apple HIG-Native Dictation HUD:** Redesigned the floating HUD to strictly adhere to Apple's Human Interface Guidelines for transient feedback panels.
- **Borderless Glassmorphism:** Removed the distracting grey outline/border around the HUD, adopting a clean, borderless `.ultraThinMaterial` surface with subtle system shadows.
- **System Components:** Replaced custom decorations and animations with native SF Symbols (`mic.fill`), native indeterminate `ProgressView()`, and `⎋ Esc` keycap indicator.

## [0.2.1] — 2026-11-20

### Fixed

- **Multilingual Smart Correction across all languages.** Smart Correction
  now works seamlessly in German, Spanish, Arabic, French, Italian,
  Portuguese, Dutch, Chinese, Japanese, Russian, and all other languages.
  Language retention is strictly enforced to prevent unexpected translation
  to English.
- **Multilingual self-corrections and fillers.** Added native recognition
  for foreign self-correction cues (e.g. German *"ich meinte"*, *"nein warte"*,
  Spanish *"perdón"*, *"quise decir"*, Arabic *"عفواً"*, *"أقصد"*) and
  conversational filler words (*äh*, *ähm*, *eh*, *este*, *يعني*, etc.).

## [0.2.0] — 2026-11-20

### Added

- **Smart on-device correction via Apple Foundation Models.** Whistral now
  post-processes raw Voxtral speech transcripts using Apple's on-device
  `FoundationModels` framework (Apple Intelligence).
- **Spoken self-correction and filler removal.** Automatically detects and
  resolves speaker self-corrections across sentence boundaries (e.g.
  *"Can we do a meeting tomorrow at 10? Oh, sorry, I meant 11 a.m."* →
  *"Can we do a meeting tomorrow at 11 a.m.?"*), removes spoken filler words
  (*uh*, *um*, *like*, *you know*), and eliminates false starts and repetitions.
- **Speed vs. Quality modes.** Both Smart Correction and Voxtral STT offer
  dedicated presets for low latency or higher accuracy:
  - Smart Correction: `Speed (Fast)` and `Quality (Accurate)`.
  - Voxtral STT: `Speed (Fast)` (240 ms), `Medium` (480 ms, default),
    `Quality (Accurate)` (720 ms), and `Custom`.
- **Background session prewarming.** The Apple Foundation Model session is
  pre-allocated and warmed in the background when dictation begins, minimizing
  turn-around latency when the user stops speaking.
- **Updated welcoming onboarding.** The first-launch experience now introduces
  both Voxtral STT and on-device Smart Correction.

## [0.1.1] — 2026-11-20

### Fixed

- **First-launch onboarding now reliably appears.** The welcome window was
  created but could fail to surface, because Whistral is a menu-bar
  (.accessory) app: showing the window didn't activate the app, so on a
  clean first launch the "Welcome to Whistral" window stayed behind other
  apps' windows (or appeared unactivated). The onboarding and Settings show
  paths now explicitly activate the app and unhide it before bringing the
  window frontmost, so the welcome flow reliably appears on first launch.

## [0.1.0] — first release

_2026-11-19_

Requires an Apple Silicon Mac (M1 or later) on macOS 27.2 or newer, ~4 GB of free disk space for the default model (~9 GB with the BF16 variant), and microphone and Accessibility permissions.

### Added

- **Local streaming dictation.** Hold a global shortcut (default ⌥Space, works
  in any app) to speak and have your words typed at the cursor, with no
  push-to-talk round trip if you prefer toggle mode instead.
- **On-device speech recognition** via Mistral AI's Voxtral Mini 4B Realtime,
  running locally on the MLX stack through the
  [voxmlx](https://github.com/awni/voxmlx) pipeline — 6-bit quantized model by
  default (~3.9 GB, downloaded once), with the BF16 original (~8.6 GB)
  selectable in settings. Automatic recognition across 13 languages: Arabic,
  Chinese, English, French, German, Hindi, Italian, Dutch, Portuguese,
  Japanese, Korean, Russian, and Spanish.
- **Live HUD.** A floating, non-activating panel near your cursor shows a
  responsive waveform and streaming partial text while you speak; Esc cancels,
  and the animation respects Reduce Motion.
- **Text insertion at the cursor.** Transcribed text lands in the focused
  field via a paste that briefly borrows, then restores, your clipboard; a
  synthetic-keystroke mode is available for apps that dislike synthetic
  pastes, and if insertion fails the transcript is copied to the clipboard
  with a clear on-screen message so nothing is lost.
- **Guided onboarding.** A brief first-run flow with an honest pre-permission
  screen (the system alert still makes the actual grant), Accessibility setup,
  engine bootstrap, and a one-time model download that can finish in the
  background — onboarding never traps you on a denied permission.
- **Settings window** with General, Dictation, Engine, and About panes:
  re-recordable global hotkey (modifier + key required), hold-vs-toggle
  trigger, insert-at-cursor toggle, insertion method, streaming delay tokens
  (80 ms–2400 ms), sound feedback, launch at login, and the model picker.
- **Menu bar presence and recent transcripts.** A status item with a live
  state menu (dictation toggle, engine status, recent transcripts ready to
  copy), plus a "Show Whistral in Menu Bar" recovery path and onboarding
  guidance for when macOS hides the icon.
- **GPU worker-thread engine.** A small Python sidecar (voxmlx on MLX) runs on
  a dedicated worker thread and streams transcriptions to the app over a
  length-prefixed protocol; crash restarts are bounded by a capped backoff.
- **Subtle feedback cues**, using standard system sounds when dictation starts
  and finishes (optional, off-able in settings).
- **Release packaging script and continuous integration** for the open-source
  build.
- **Documented performance.** End-to-end latencies measured on Apple M5
  (16 GB unified memory) with the default 6-bit model: first partial text in
  about 0.7 s, dictation finalized about 0.6 s after you stop, model load
  about 1 s cached — see `Tests/perf-report.md` and `Tests/bench_latency.py`.

### Changed

- Default model switched to the voxmlx-native 6-bit community port
  (`mlx-community/Voxtral-Mini-4B-Realtime-6bit`); the earlier 4-bit port has
  an incompatible flat configuration. The BF16 original remains available.
- Entire interface copy audited against Apple's Human Interface Guidelines:
  title-case actions with correct ellipsis usage, consistent "dictation"
  terminology across the menu, HUD, onboarding, and settings, button wording
  that reserves "Allow" for the system permission alert, and error messages
  that always state what happened and what to do next.
- Status item behavior made HIG-compliant and orphan-proof: it is shown
  programmatically on launch, a menu item can restore it if it is hidden, and
  onboarding explains how to get it back.
- The hotkey recorder requires a modifier or function key, so plain typing can
  no longer be swallowed while re-binding the shortcut.

### Fixed

- **Dictation reliability end to end.** A pipe-handling defect meant the
  engine silently received no audio or commands at all; audio and commands now
  flow through a serial write queue with a loud error if a frame is ever
  dropped, and the model auto-loads on launch so dictation works after every
  relaunch instead of only after touching settings.
- **Session hardening.** Dictation sessions are guarded with start (30 s),
  finalization (45 s), and 5-minute maximum-duration watchdogs; a lost hotkey
  release can never leave the microphone recording indefinitely; error paths
  always stop capture; and stale engine events are rejected so a crashed
  session's leftovers can't corrupt the next one.
- **Engine wedges.** Switching models while dictating could deadlock the
  engine's command reader against a live session — model loads now queue on
  the GPU worker thread, and a crashing engine restarts at most three times
  instead of forever.
- **HUD races.** A new dictation session's HUD could be dismissed by a
  fade-out or timer belonging to the previous one; the panel now anchors once
  per appearance and generation-guards all delayed hides.
- **Audio devices.** Changing or disconnecting the input device mid-dictation
  now ends the capture gracefully and flushes what was heard instead of
  dropping the session; failed microphone setup no longer leaves the audio tap
  installed.
- **Clipboard safety.** Paste-based insertion verifies the clipboard before
  restoring it (refusing to clobber richer contents), double-checks which app
  is frontmost — falling back to synthetic keystrokes, fail-closed if focus
  can't be verified — and on failure copies the transcript instead of
  re-pasting it blindly.

### Security

- The app is unsandboxed — the App Sandbox is deliberately disabled so the
  local Python sidecar can bootstrap its engine environment — and requests
  only two permissions, microphone and Accessibility, each with a candid
  purpose string.
- All audio and text processing happens on-device: audio exists only in memory
  while you are dictating and is never written to disk or transmitted, and the
  sole network call is the one-time model download from Hugging Face.
- Session-token guards ensure transcription text can only ever be inserted
  from the session that produced it.