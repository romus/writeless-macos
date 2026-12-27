# CLAUDE.md

Guidance for Claude Code (claude.ai/code) when working in this repository.

## Commands

```bash
make run             # build Debug and launch
make test            # WritelessCore tests (swift test, no app host)
make build           # build Debug
make project         # regenerate Writeless.xcodeproj after editing project.yml
make release         # Release build, signed with SIGN_IDENTITY (default: ad-hoc)
make zip             # release + Writeless-<version>.zip + SHA256
make cask            # render the Homebrew cask for the built archive
make install         # copy the release build into /Applications
make uninstall       # remove it from /Applications (settings and models kept)
make setup-signing   # write Config/Local.xcconfig from your Apple Development cert
make version         # print MARKETING_VERSION
```

Logs (zsh has a builtin `log`, hence the path): `/usr/bin/log show --predicate 'subsystem BEGINSWITH "dev.romus.writeless"' --last 10m --info`

## Architecture

Menu-bar-only app (`LSUIElement`). AppKit owns the lifecycle and the windows; SwiftUI
draws the settings rows and the pill.

- **`Writeless/App`** — `Main` (explicit `static main()`, strong app delegate),
  `AppState` (`@Observable`, everything the UI reads), `AppCoordinator` (wires
  everything, performs the side effects of the state machine).
- **`Writeless/MenuBar`** — status item and its menu; items are created once and
  shown or hidden per state. `FileProgressMenuView` is the progress block in the
  menu, `StatusIcon` draws the glyph with a progress line under it.
- **`Writeless/Settings`** — window controller plus the SwiftUI rows and the
  shortcut recorder.
- **`Writeless/Pill`** — non-activating `NSPanel` with the recording capsule.
- **`Writeless/Hotkey`** — Carbon hot key, keyboard-layout key names, system
  shortcut conflicts.
- **`Writeless/Audio`** — `AVAudioEngine` capture, resampled to 16 kHz mono, plus
  `AudioDevices`, the CoreAudio device list and its change notifications. There are
  two `AudioRecorder`s: the dictation, and a `.monitor` one that runs only while
  Settings is open and keeps nothing but the level. `AudioFileReader` decodes an
  audio file to the same 16 kHz mono, a stretch at a time.
- **`Writeless/Transcription`** — `ModelStore` (files on disk),
  `TranscriptionEngine` (actor that owns the model's lifecycle: download, load, clear),
  `SpeechBackend` and its two actors, `WhisperBackend` (WhisperKit) and `TinyASRBackend`
  (tinyasr, a C library), `TinyASRDownloader`, `FileTranscriber` (the piecewise
  loop over an audio file) and `ParagraphFormatter`, the one place that talks to
  Apple's Foundation Models.
- **`Writeless/System`** — permissions, preferences, login item, sounds, logging,
  the clipboard a dictation ends up on, `TranscriptWriter` for the `.md` a file ends
  up as, and `FilePanels`, the two open panels.
- **`Writeless/Support`** — the Obj-C exception guard, because AVFAudio raises
  where it ought to throw.
- **`Packages/WritelessCore`** — pure logic, no AppKit and no WhisperKit: shortcut
  model and validation, model, language and input-device catalogs, model folder
  layout, speech gate, transcript cleaner, sentence splitter and paragraph layout,
  level meter, `PhaseMachine`, `TinyASRCatalog` and `Gzip`, and for files `PauseFinder`,
  `FileTranscriptionProgress` and `TranscriptDestination`. This is where tests live.
- **`Packages/CTinyASR`** — a binary target with the prebuilt tinyasr static library.

Flow: hotkey → `PhaseMachine.decide` → `AppCoordinator` starts `AudioRecorder` →
stop → `SpeechGate` → `TranscriptionEngine.transcribe` → `TranscriptCleaner` →
`ParagraphFormatter` (only with the Paragraphs toggle on and Apple Intelligence available) →
`Clipboard`. The ⌘V is the user's.

Files: "Transcribe File…" or `open -a` → `AppCoordinator.enqueueFiles`
→ `FileTranscriber` reads ~150 s stretches through `AudioFileReader`, cuts each at the
longest pause in its last 30 s (`PauseFinder`), gates it (`SpeechGate`), pads it with 2 s of
silence and hands it to the same `TranscriptionEngine.transcribe` → `TranscriptCleaner` →
`ParagraphFormatter` → `TranscriptWriter` writes `Name.md` next to the recording. The job
is `AppState.fileJob`, orthogonal to `PhaseMachine`: a dictation can run alongside, and
several files queue up.

## Things that will bite you

**Swift 6, default MainActor isolation.** The app target sets
`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so anything touched off the main thread
must opt out explicitly — `AudioRecorder`, `ModelStore` and `Log` are all
`nonisolated`. A tap block formed in a MainActor context crashes at runtime on the
audio thread. Callbacks from timers, notifications and Carbon hop back with
`MainActor.assumeIsolated`. A `nonisolated deinit` cannot touch Carbon pointers, so
cleanup is explicit (`GlobalHotkey.unregister()`).

**WhisperKit 1.1.0** (`argmaxinc/argmax-oss-swift`, pinned exactly). Verified
behaviours the code depends on:

- `detectLanguage: true` is required for automatic language detection. A nil
  language alone prefills `<|en|>` and everything comes out English.
- `windowClipTime: 0` is required, or clips shorter than one second decode to
  nothing (the default clips one second off the end of every window).
- `noSpeechThreshold` does nothing: `noSpeechProb` is hardcoded to 0 upstream. Our
  own `SpeechGate` is the silence filter.
- `tokenizerFolder` must be set, or the tokenizer lands in `~/Documents/huggingface`
  and macOS asks for Documents access.
- `WhisperKit.download` resolves successfully when cancelled, returning a partial
  folder, and the VAD path drops per-chunk errors — so check `Task.checkCancellation()`
  and the files on disk afterwards.
- `WhisperKit` is not Sendable. It is imported in `WhisperBackend.swift` only,
  with `@preconcurrency`, and never leaves that actor.
- Models: `<base>/models/argmaxinc/whisperkit-coreml/<folder>`, tokenizer at
  `<base>/models/openai/whisper-*`. A `.writeless-ready` marker records the first
  successful load, which is how a slow first Neural Engine specialization is told
  apart from a fast cached load.
- The Core ML models are memory-mapped once loaded. Deleting them out from under a
  live pipeline succeeds on APFS and reclaims nothing: the backend is left reading unlinked
  inodes. Clearing the cache therefore goes through the engine — drain the in-flight
  preparation, `unload()`, delete — and only while `phase == .idle`. Nothing is
  re-downloaded afterwards, so `ModelStatus.missing` has to stay escapable: the first
  dictation starts the download, and `downloadPrompt` puts the same action in Settings
  and in the menu.

**TinyASR** (`dkaraush/tinyasr`, pinned in `scripts/build_tinyasr.sh`; models from
`TelegramMessenger/TinyASR`, pinned by revision and SHA-256 in `TinyASRCatalog`). Verified:

- Speech that starts on the first sample is lost: a lone "Hello" came back empty until 0.3 s
  of zeros went in front. `SpeechGate`'s own lead-in is clamped to the start of the recording,
  so `TinyASRBackend` pads every call itself.
- Long trailing silence is a risk instead: some packs (sl, hr, bs, id, ms) hear a "thank you"
  in 1.5 s of it (upstream issue 29), so `FileTranscriber`'s 2 s tail is for WhisperKit only.
- There is a pack per group of languages, so the *language* decides which files TinyASR needs:
  `Preferences.model` depends on both preferences, and picking another language can start a
  download. Two files, the VAD and the language detector, are shared by all packs.
- A recognition takes exactly one language and never guesses. `tinylid` picks it first, among
  `TinyASRCatalog.detectedLanguages`: English, Russian and the languages of macOS, whose packs
  are all loaded. Not all 71: each would need its pack on disk in advance, and close languages
  get confused. Offered Ukrainian, it heard it in 2 of 50 Russian clips; offered only en and
  ru it was right on all 100.
- Words carry a `join` flag when they are written without a space (Chinese, Thai, Khmer).
- 50 FLEURS clips per language, same clips for both, word error rate: TinyASR 6.1% ru and
  7.3% en, Whisper Large 4.6% and 4.6%. About 0.1 s per clip against 0.7–0.9 s.
- The C calls are synchronous and hold the actor, so a dictation during a file job waits for
  the piece in flight: up to 0.8 s on an M5 Pro.
- Use the file API, not the live session: sessions drop the first word of a sentence after a
  commit (upstream issue 30).
- It is GPL-3.0-or-later, which is why the app is too. Whoever gets the binary has to be able
  to get the matching source, so the library and the archive of its source are committed side
  by side in `Packages/CTinyASR`.
- To update it: move `TINYASR_COMMIT`, run the script (needs cargo), commit both files it
  writes, and change the commit in `THIRD_PARTY_NOTICES.md`.

**Foundation Models (the Paragraphs toggle).** Whisper has no notion of a paragraph, so
`ParagraphFormatter` asks the on-device Apple Intelligence model (`FoundationModels`, macOS 26+)
where paragraphs begin. Verified behaviours the code depends on:

- The model only ever sees a numbered list of sentences and answers with sentence numbers
  (`@Generable`). Asked for the formatted text itself it swapped synonyms in and took five
  times longer. `ParagraphLayout` rebuilds the text from the original sentences, so
  the words on the clipboard are always Whisper's.
- Russian is not in `supportedLanguages`, yet Russian lists are split correctly and no
  `unsupportedLanguageOrLocale` is thrown. Treat that as luck, not a contract: every failure
  path ends in the flat transcript.
- Judgement collapses on long lists (48 sentences came back as 31 paragraphs), hence
  `ParagraphWindows` of at most 14 sentences, cut to even sizes because every window starts a
  paragraph. Short paragraphs are glued back by `ParagraphLayout`. `contextSize` is 8192 tokens.
- `SystemLanguageModel.default.availability` has to be `.available`: Apple Intelligence must be
  switched on in System Settings (which is only possible when the Mac and Siri language are
  supported ones; Russian is not), and after switching on the model downloads for a while
  (`modelNotReady`). Nothing in the app can enable it; `Permissions.openAppleIntelligenceSettings`
  opens the pane, and the coordinator re-reads availability every two seconds while Settings is
  open.
- The target defaults to MainActor isolation, so the `@Generable` struct and the formatter are
  `nonisolated`; otherwise the macro's generated initialiser is MainActor-isolated and fails to
  satisfy the protocol. The deployment target stays macOS 14: `FoundationModels` is weak-linked
  automatically and every use sits behind `#available(macOS 26, *)`.

**File transcription.** Things verified while building it:

- WhisperKit's `VADAudioChunker` (used for any array longer than 30 s) drops whatever
  follows its last cut when that is a second or less. Every piece gets 2 s of zeros
  appended (`FileTranscriber.tailPaddingSeconds`) so a real remainder is always longer.
- WhisperKit's `.incremental` file loading exists but is not used: it decodes chunks
  one at a time, and reports position only through the instance-level
  `segmentDiscoveryCallback`, which a concurrent dictation would feed too. Progress
  comes from piece completion instead, which is why the file loop is ours.
- `FileTranscriber` is an actor on purpose. With `SWIFT_APPROACHABLE_CONCURRENCY` a
  `nonisolated async` function runs on its caller's actor, and the caller is the
  main one.
- `AudioFileReader` must answer `.endOfStream` from the converter's input block at EOF,
  or the resampler never flushes its tail. The recorder deliberately never does that.
- No drag-and-drop onto the status item, although the design asked for it. It was built
  (a transparent subview over `NSStatusBarButton`, forwarding `mouseDown`) and removed:
  dragging a file up to the menu bar triggers macOS's own hot edge and brings up
  Mission Control, so the drop never reaches the item. The menu item and `open -a` are
  the ways in.
- The drawing handler of a composed `NSImage` can run on any thread; `StatusIcon` is
  `nonisolated` and the handler captures only a symbol name and a number.
- Writing into Documents, Desktop or Downloads triggers the one-time folder consent
  prompt (the usage strings are in `Config/Base.xcconfig`). The write runs in a detached
  task so the prompt never blocks the main actor.
- `ParagraphFormatter`'s 10 s timeout is per window, not per transcript: an hour of
  speech is dozens of windows, and a single budget for all of them meant a long file
  always fell back to flat text.
- Cancelling a file job takes effect at the end of the piece in flight: the VAD path
  swallows cancellation, and `engine.transcribe` only checks it afterwards.

**Never hand `installTap` a format you read yourself.**
`installTap(onBus:bufferSize:format:)` compares the format it is given against what
the engine's graph believes the hardware is doing, and reports a mismatch by
*raising* an `NSException` — which Swift cannot catch, so it is an `abort()`.
Reading `outputFormat(forBus: 0)` and passing it straight back is exactly how the
two drift apart: touching `inputNode` realises the IO unit at one rate, and anything
that moves the device afterwards leaves the graph a step behind. AirPods run their
microphone at 24 kHz while every built-in input is 48 kHz, so this crashed every
recording on AirPods and none on the internal mic. The tap is installed with
`format: nil` — AVFAudio then reads the bus itself and has nothing to disagree with —
and the converter is rebuilt from `buffer.format` whenever that moves, instead of
being fixed at start. `WLExceptionGuard` wraps the call anyway, so a raise that does
get through becomes `RecorderError.engineRefused` and a "Microphone unavailable"
notice rather than a crash report.

Two smaller traps in the same tap: `AVAudioFrameCount(Double(frameLength) * ratio)`
is an unconditional Swift trap when the buffer reports a zero sample rate, which a
Bluetooth input does while its link comes up; and `self.engine` has to be assigned
*before* `engine.start()`, or a throw from `start()` leaves teardown with nothing to
find and the engine is released with a live tap.

**Pinning the input device.** `kAudioOutputUnitProperty_CurrentDevice` on the input
node's audio unit swaps the IO unit's device behind the engine's back, and the engine
notices roughly 100 ms after `start()` and posts `AVAudioEngineConfigurationChange`.
Taking that notification at face value stopped each recording after a tenth of a
second, which the speech gate then reported as "No speech detected". The pin now
happens only when the user picked a specific microphone; "System Default" needs no
pin, so the common case never provokes the notification at all. When a change does
arrive and the tap no longer fits, the recorder re-binds onto the wanted device — or
the system default, if that device has gone — and keeps what it has already captured:
everything is resampled to 16 kHz mono before it is kept, so a 24 kHz half and a
48 kHz half simply abut. Three failed re-binds in one recording and it gives up with
`onInterrupted`. A device that just goes quiet is caught by the stall watchdog, whose
five-second window restarts on every re-bind. The per-recording facts (`Recording
from … Hz`, `Captured … samples`) and every phase transition are logged at `info`,
because `debug` is not persisted and the alternative is reading CoreAudio's own log.

**Global shortcut.** `RegisterEventHotKey` reports success even for chords macOS
owns, and the system wins — `CopySymbolicHotKeys` is the only way to notice, and the
default ⌥⌘Space is "Show Finder search window" on a stock system. Since macOS 15,
⌥-only and ⌥⇧-only chords never fire, so they are refused.

**Menus and timers.** Timers that update the menu header or the pill must be added to
`RunLoop.main` in `.common` mode, or they freeze while a menu is open.

**Focus.** The pill is a non-activating panel and must never become key. When the
settings window closes, the app hides itself (`NSApp.hide`) so focus returns to the
app the user was typing in; otherwise their own ⌘V lands nowhere.

**The pill over full-screen apps.** It needs all of: an `NSPanel` with `.nonactivatingPanel`
from `init`, an accessory app, a level of at least `.statusBar`, and `.canJoinAllSpaces` +
`.fullScreenAuxiliary` — and *not* `.stationary`, which keeps the window with the desktop and
left the pill on the ordinary Spaces while the user dictated into a full-screen Ghostty. It is
ordered in again whenever the active Space or the displays change, and placed only when it
appears, not on every tick, so it does not chase the pointer to another display. The `pill`
log category records where it was shown and whether the window server actually put it on screen.

**Two names.** The product is "Write Less": `PRODUCT_NAME` and the display names, so the
bundle is `Write Less.app` and the process is `Write Less` — quote it in `pkill -x`, or it
silently matches nothing. Everything an identifier hangs off keeps the old spelling on purpose:
the bundle ids, the Xcode project, target and scheme, the `Writeless/` source folder,
`WritelessCore`, the cask token, the release archive `Writeless-<version>.zip`,
`~/Library/Application Support/Writeless/Models` and `.writeless-ready`. Renaming any of those
orphans a permission, a preference or a 630 MB model download. The Makefile keeps the three
roles in separate variables (`APP_NAME`, `PROJECT_NAME`, `ARCHIVE_NAME`).

**No auto-paste.** The transcript stops at the clipboard on purpose. Synthesizing ⌘V
needed the Accessibility permission, was swallowed by password fields and Secure
Keyboard Entry anyway, and — because nothing records which app the recording started
in — dropped the text into whatever had focus a moment later, in the middle of
whatever the user was typing. Bringing it back brings all three problems with it.

## Versioning and release

- The version lives in `Config/Version.xcconfig` (`MARKETING_VERSION`), read by
  Xcode, the Makefile and CI.
- Bundle ids: `dev.romus.writeless` (Release), `dev.romus.writeless.dev` (Debug), so
  a development build never shares permissions or preferences with an installed one.
- Tagging `v*` runs `.github/workflows/release.yml`: build, archive, GitHub release,
  install smoke test through a temporary tap, then a pull request against the
  shared tap `romus/homebrew-tap` through its bump action
  (`romus/homebrew-tap/.github/actions/bump`). The cask template is
  `scripts/render_cask.sh`; the tap's own copy is never edited by hand.
- Releases are ad-hoc signed. Their signature changes every build, so Homebrew cannot
  carry the Gatekeeper approval forward and the cask drops the quarantine flag in
  `postflight_steps`. Switching to a stable identity (`SIGN_IDENTITY=…`) makes the
  Gatekeeper approval and the Microphone grant survive upgrades; remove the
  `postflight_steps` block then.
