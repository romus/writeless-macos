# Write Less

Speech to text in the macOS menu bar. Press a shortcut, talk, press it again — the
transcript lands on your clipboard, ready to paste. Everything runs on your Mac:
no account, no network after the model is downloaded.

| Press ⌥⌘Space and talk | Press it again, then ⌘V |
|---|---|
| ![An empty reply window; below it, the recording capsule with a red dot, a waveform and the time 0:11](docs/images/dictate.png) | ![The same window with the dictated English text pasted in; the capsule says "Copied — press ⌘V"](docs/images/paste.png) |

The text in the second picture is what the default model made of 15 seconds of English
speech, with nothing corrected by hand.

Version 2 is a native Swift rewrite. [Version 1](https://github.com/romus/writeless) was Python.

## Requirements

- macOS 14 (Sonoma) or later
- Apple Silicon

## Install

```bash
brew tap romus/tap
brew trust romus/tap
brew install --cask writeless
```

Write Less asks for one permission on first launch:

- **Microphone** — to record.

Saving a file transcript into Documents, Desktop or Downloads asks once more, for
that folder.

The speech model (about 630 MB) downloads on first launch. Loading it the first time
also compiles it for the Neural Engine, which can take a few minutes; later launches
take seconds. The menu shows the progress.

## Use

- **⌥⌘Space** (default) starts and stops dictation. The menu's "Stop & Copy" does
  the same.
- A capsule at the bottom of the screen shows the level and the elapsed time while
  recording, and it never takes focus, so you can keep typing.
- The transcript goes to the clipboard; press ⌘V to paste it. Write Less never types
  for you, so a transcript can't land somewhere you didn't expect.
- **Audio files.** Pick "Transcribe File…" from the menu and choose a recording (m4a,
  mp3, wav…); `open -a "Write Less" recording.m4a` does the same. The text is written
  next to the recording as `recording.md` (an existing file is never overwritten:
  `recording 2.md`), the menu shows the progress, and dictation keeps working
  meanwhile. Several files are transcribed one after another.

If ⌥⌘Space does nothing, macOS is probably still using it for "Show Finder search
window": Settings shows "Used by a macOS shortcut" — pick another shortcut, or turn
the system one off in System Settings → Keyboard → Keyboard Shortcuts.

## Settings

Open them from the menu, or press ⌘, while it is open.

<img src="docs/images/settings.png" width="420" alt="The Write Less settings window">

| Setting | Notes |
|---|---|
| Shortcut | Click, then press a combination. Esc cancels. ⌥-only combinations are refused: macOS never delivers them. |
| Model | Whisper: Tiny (77 MB), Base (147 MB), Small (486 MB), Medium (1.5 GB), Large (627 MB, large-v3-turbo — the default, and the most accurate for its size). Or [TinyASR](https://github.com/dkaraush/tinyasr) (about 40 MB per group of languages): about ten times faster than Large and somewhat less accurate. |
| Language | Automatic detection, or a fixed language when detection keeps guessing wrong on short phrases. TinyASR has 71 of Whisper's 100 languages and downloads the file for the one you pick; its automatic detection chooses between English, Russian and your macOS languages. |
| Paragraphs | Splits a long transcript into paragraphs with Apple Intelligence (macOS 26, Apple silicon). Off by default. |
| Save files to | Where file transcripts go: next to the recording (falling back to `~/Documents/Writeless` when the recording lives under `~/Library`, in a temporary folder or somewhere read-only), `~/Documents/Writeless`, or a folder of your choice. |
| Sound on finish | Plays the system "Glass" sound when a transcript is ready. |
| Launch at login | Managed through macOS login items. |
| Appearance | Light, Dark or System. |
| Advanced → Model cache | How much `~/Library/Application Support/Writeless/Models` holds. "Clear" deletes every downloaded model, the tokenizer and any half-finished download; the selected model downloads again the next time you dictate. |

Files:

- Models: `~/Library/Application Support/Writeless/Models`
- File transcripts: next to the recording, or `~/Documents/Writeless`
- Preferences: `defaults read dev.romus.writeless`
- Logs: `log show --predicate 'subsystem BEGINSWITH "dev.romus.writeless"' --last 10m --info`

## Build from source

```bash
brew install xcodegen
make setup-signing   # sign Debug builds with your Apple Development certificate
make run             # build and launch
make test            # WritelessCore tests
make release         # signed release build in build/dist
make zip             # release build + archive for Homebrew
make install         # copy the release build into /Applications
make uninstall       # remove it from /Applications
```

`make install` replaces `/Applications/Write Less.app`, and warns first when Homebrew's
`writeless` cask manages that same path — a later `brew upgrade` would overwrite the local
build. `make uninstall` removes the app again; it refuses if something else occupies that
path, keeps the models and preferences, and leaves the login item alone — turn "Launch at
login" off before uninstalling, or clear the leftover entry in System Settings → General →
Login Items.

`project.yml` is the source of truth for the Xcode project; run `make project` after
changing it. `make setup-signing` is worth doing once: ad-hoc signatures change on
every build, and macOS ties the Microphone permission to the signature, so without
it you re-grant it constantly.

Releases are ad-hoc signed by default. To use a real identity:

```bash
make zip SIGN_IDENTITY="Developer ID Application: …"
```

## License

© 2026 romus. [GPL-3.0-or-later](LICENSE), from version 2.2.0 on: the app links
tinyasr, which is under the same license. Everything else it includes or downloads
is listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
