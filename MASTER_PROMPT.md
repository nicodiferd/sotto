# Sotto: master build prompt

You are building **Sotto**, a private, local-first voice dictation app for macOS. Press a shortcut, speak, and polished text lands on the clipboard and at the cursor. Everything runs on device. Nothing the user says is ever lost.

Follow this document as the single source of truth. Where it is silent, pick the simplest option that keeps the guarantees in section 2.

## 1. Product in one paragraph

The user presses a customizable global shortcut and speaks. Sotto records the microphone, transcribes on device, fixes grammar and punctuation without changing meaning or tone, copies the result to the clipboard and pastes it into the focused app. Every dictation is stored twice (what was said, what was delivered) in an encrypted, searchable history with automatic backups, so anything can be recovered later.

## 2. Non-negotiable guarantees

1. **No loss.** A dictation row exists on disk before the first audio sample is captured. Audio is flushed to disk about once per second while recording. A crash, force quit or power loss at any point loses at most the last second of audio.
2. **Recovery.** On launch, any dictation not in a finished state is recovered automatically: its audio journal is re-read, transcribed and cleaned, and it appears in history flagged as recovered.
3. **Original and corrected are separate.** `raw_text` (verbatim model output) and `clean_text` (corrected) are stored in separate fields. Cleanup can never overwrite the original. Raw text is committed before cleanup starts.
4. **Local only.** No network calls except the one-time model downloads from Hugging Face. No telemetry, no analytics, no accounts.
5. **Encrypted at rest.** All transcript text and all audio on disk are encrypted with AES-256-GCM. The key lives in the macOS Keychain, never on disk in the clear, never in logs.
6. **User control.** Recording only happens between an explicit start and stop, with a visible indicator the whole time. Retention, backups, cleanup and auto-paste are all user settings. "Delete everything" really deletes everything.

## 3. Decisions already made

| Topic | Decision |
|---|---|
| Platform | macOS 14+, Apple Silicon, native Swift 6 and SwiftUI |
| Speech to text | NVIDIA Parakeet TDT 0.6b v3, CoreML build `FluidInference/parakeet-tdt-0.6b-v3-coreml`, via the FluidAudio Swift package |
| Cleanup | Local LLM through `mlx-swift-lm`. Preferred `mlx-community/Qwen3.5-4B-MLX-4bit`; if the Swift loader does not support it, fall back to the best supported small instruct model and record the choice in the README |
| Output | Copy to clipboard and auto-paste at the cursor (toggle in Settings) |
| Audio retention | Default: delete audio once the text is safely saved. Options: 30 days, forever |
| Backups | Rolling encrypted snapshots in a local folder, location changeable |
| Distribution | Personal use, built and run locally, signed with the local Apple Development identity |

## 4. Technology stack

- **Language and UI:** Swift 6, SwiftUI, AppKit where SwiftUI falls short (floating panel, pasteboard, event posting).
- **Project:** XcodeGen `project.yml` generates `Sotto.xcodeproj`. Build with `xcodebuild` (MLX needs the Metal toolchain, so plain `swift build` is not enough).
- **Packages:** FluidAudio (speech), mlx-swift-lm (LLM), KeyboardShortcuts (global shortcut and recorder UI). Nothing else.
- **Audio:** AVAudioEngine input tap, converted to 16 kHz mono.
- **Storage:** system SQLite (WAL, `synchronous=FULL`) through a small wrapper. CryptoKit for AES-GCM. Security framework for Keychain.
- **App shape:** menu bar app (`LSUIElement`) with a dashboard window, not sandboxed (needs to post a paste keystroke), hardened runtime with the audio-input entitlement.

## 5. Architecture

```
Hotkey ─▶ DictationController (state machine, @MainActor)
            │ start                       │ stop
            ▼                             ▼
      AudioRecorder ──chunks──▶ AudioJournal (encrypted, append-only)
            │ samples                     
            ▼
      Transcriber (Parakeet) ──raw──▶ Store.saveRaw ──▶ Cleaner (LLM) ──clean──▶ Store.saveClean
                                                                        │
                                                   OutputService: clipboard + paste
                                                                        │
                                        Retention (delete audio) + BackupService (snapshot)
```

Modules, one responsibility each:

- `DictationController`: owns the state machine `idle → recording → transcribing → cleaning → idle`, and the error path. The only place that sequences the pipeline.
- `AudioRecorder`: microphone capture, level metering for the HUD, hands 16 kHz mono samples to the journal.
- `AudioJournal`: append-only encrypted file per dictation. Each chunk is `length + AES-GCM sealed box`. Readable even if truncated mid-chunk.
- `Transcriber`: loads Parakeet once, keeps it warm, `transcribe([Float]) -> String`.
- `Cleaner`: loads the LLM lazily, keeps it warm, `clean(String) -> String` with guardrails (section 7).
- `Store`: SQLite persistence, encryption of text fields, in-memory decrypted index for instant search.
- `Vault`: Keychain key management and AES-GCM helpers. Recovery key export and import.
- `BackupService`: snapshots, pruning, restore.
- `OutputService`: clipboard write, synthetic Cmd+V, Accessibility permission check.
- `RecoveryService`: launch-time scan and repair of unfinished dictations.
- `Settings`: typed wrapper over UserDefaults (no secrets in defaults).

## 6. Data model

Table `dictation`:

| Column | Notes |
|---|---|
| `id` | UUID text, primary key |
| `created_at` | Unix seconds |
| `duration` | seconds of audio |
| `status` | `recording`, `transcribing`, `cleaning`, `done`, `failed` |
| `raw_enc` | AES-GCM blob of the verbatim transcript |
| `clean_enc` | AES-GCM blob of the corrected text, nullable |
| `word_count` | of the delivered text |
| `target_app` | name of the frontmost app at start |
| `stt_model`, `llm_model` | which models produced it |
| `audio_file` | journal filename, null once deleted |
| `recovered` | 1 if finished by crash recovery |
| `pasted` | 1 if auto-paste was performed |
| `error` | last error message, nullable |

Files live in `~/Library/Application Support/Sotto/`: `sotto.sqlite`, `audio/<id>.sjournal`, `backups/` (default backup location), `models/` if a package lets us choose.

## 7. Cleanup rules (the LLM contract)

System prompt intent: you are a transcription editor, not an assistant. Fix punctuation, capitalization, spelling and grammar. Remove filler words and false starts. Apply spoken self-corrections ("at five, no, six" becomes "at six"). Keep the speaker's words, meaning, tone and language. Never answer questions in the text, never add content, never summarize. Output only the corrected text.

Guardrails in code, because small models drift:

- Low temperature, output capped relative to input length.
- Reject the result and fall back to the raw transcript if it is empty, far longer or far shorter than the input, or begins with assistant boilerplate.
- Strip reasoning tags and wrapping quotes.
- If cleanup is off, fails or times out, the raw transcript is delivered. The user is never left with nothing.

## 8. Features

**Dictation**
- Global shortcut, customizable in Settings. Two modes: hold to talk, and press to start and press to stop.
- Escape cancels a recording. The audio is kept for 7 days as a cancelled row so a mistaken cancel can still be transcribed from History.
- Floating HUD pill near the bottom of the screen: live level meter while recording, then "Transcribing", "Polishing", "Copied".
- Start and stop sounds (optional).

**Output**
- Clipboard always. Auto-paste when enabled and Accessibility is granted. If not granted, copy only and say so.
- Second shortcut: paste the last dictation again.

**History and retrieval**
- Full history, newest first, instant search over both raw and clean text.
- Detail view with Corrected and Original side by side or tabbed, copy buttons for each, re-run cleanup, delete.
- Menu bar menu lists the last five dictations for one-click copy.
- Export history to JSON or Markdown (plaintext, explicit user action with a warning).

**Backups**
- Encrypted snapshot after dictations (debounced) and at least daily. Keep the newest 30 by default.
- Restore from a snapshot in Settings. Reveal backup folder in Finder.
- Recovery key: show and copy once behind a confirmation, so backups stay readable on another Mac.

**Privacy controls**
- Audio retention: until transcribed, 30 days, forever.
- Pause dictation history (deliver text but store nothing beyond the session) is out of scope for v1; note it in the README.
- Delete all data: database, audio, backups and Keychain key.

## 9. Interface

- **Menu bar:** icon reflects state (idle, recording, working). Menu: start or stop, recent dictations, open dashboard, settings, quit.
- **Dashboard window:** sidebar with Home, History, Settings.
  - Home: stat tiles (words dictated, dictations, time speaking, estimated time saved against typing at 40 wpm), a 14-day activity chart, model status, permission status with fix buttons.
  - History: search field, list, detail pane.
  - Settings: grouped forms for Shortcut, Output, Cleanup, Privacy, Backups, Models.
- **Onboarding:** first run opens the dashboard on a setup checklist: microphone permission, Accessibility permission, speech model download and polish model download, each with its own status and action button.
- Native macOS look. System fonts, system materials, light and dark mode, full keyboard navigation, VoiceOver labels on every control.

## 10. Brand

- **Name:** Sotto, from *sotto voce*, "in a quiet voice". Short, easy to say, fits a private tool.
- **Tagline:** Say it quietly. Keep it all.
- **Logo:** a rounded-square app icon with a deep indigo to violet gradient and five white rounded bars forming a calm waveform that rises and falls, the middle bar tallest. The menu bar glyph is the same five bars as a template image.
- **Color roles:** `accent` violet, `recording` warm red, `success` green, everything else from system semantic colors.
- **Voice:** plain, calm, short sentences. No exclamation marks.

## 11. Security and privacy checklist

- AES-256-GCM for every transcript field and audio chunk, unique nonce per seal.
- 256-bit key generated with `SymmetricKey(size: .bits256)`, stored as a Keychain generic password, accessible after first unlock, this device only.
- No secret or transcript text in logs, crash messages or UserDefaults.
- Microphone usage string explains the purpose. The engine stops and the tap is removed the moment recording ends.
- Clipboard writes happen only for the finished dictation.
- Hardened runtime on. Only the audio-input entitlement.
- Model downloads over HTTPS from Hugging Face only, once.
- Deleting a dictation removes its row and its audio journal.

## 12. Build order

1. Project skeleton: `project.yml`, Info.plist, entitlements, packages resolve, empty app builds and launches.
2. `Vault` and `Store` with unit-style self checks (encrypt, decrypt, search, crash-safe pragmas).
3. `AudioRecorder` and `AudioJournal`, then `Transcriber`. Prove a spoken sentence comes back as text.
4. `DictationController`, hotkey, HUD, `OutputService`. End-to-end dictation without cleanup.
5. `Cleaner` with guardrails.
6. `RecoveryService`, retention, `BackupService`.
7. Dashboard, history, settings, onboarding.
8. App icon and menu bar glyph, generated by script.
9. README with run steps, permissions, where data lives and how to restore.

## 13. Definition of done

- `xcodebuild` builds clean and the app launches from the build folder.
- A dictation goes from shortcut to pasted text with both versions in history.
- Killing the app mid-recording and relaunching produces a recovered dictation.
- The database contains no readable transcript text when inspected with `sqlite3` or `strings`.
- A backup snapshot exists after a dictation and restores correctly.
- Every setting in section 8 exists and takes effect.
