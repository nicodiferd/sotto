# Sotto

Private, local voice dictation for macOS (Swift, SwiftUI, XcodeGen). `README.md` is the user guide, `MASTER_PROMPT.md` the original spec and its non-negotiable guarantees (section 2). Remote: `nicodiferd/sotto` (public): no real names, transcripts, audio, home folder paths or secrets in anything committed.

<!-- gstack:verify: xcodegen generate && xcodebuild -project Sotto.xcodeproj -scheme Sotto -configuration Debug -derivedDataPath build -destination 'platform=macOS,arch=arm64' -skipMacroValidation -skipPackagePluginValidation -quiet build && build/Build/Products/Debug/Sotto.app/Contents/MacOS/Sotto --selftest -->

## Build and verify

- Build with `xcodebuild` (command in the verify line above). `swift build` does not work (MLX needs the Metal toolchain). SourceKit "No such module" diagnostics in the editor are noise; trust the xcodebuild result.
- `Sotto --selftest` runs on a throwaway folder and key. Extras: `--audio <file> --vocab "A,B"` (speech and dictionary boosting), `--polish` (cleanup model, about 3 GB, cached in `~/.cache/huggingface`), `--mine` (prints Learn suggestions from real Wispr Flow, Claude Code and project data), `--survey` (lists the software found on this Mac; with `--polish [--model id] [--packs "A,B"]` also builds word packs), `--snapshot <dir>` (renders tabs to PNG).
- Meetings: `--selftest --meeting <call audio> [--meeting-mic <file>] [--people "Ana, Ben"] [--polish]` runs files through the meeting pipeline. Live system audio capture cannot be self tested: it needs a real call. `Sotto --meetings [--notes|--transcript|--draft-notes]` reads the real history, read-only.
- What must not get lost: `--selftest --only safety` runs just the checks in `SafetyTests.swift` (seconds), with `--snapshot <dir>` their screens too.
- Search: `--selftest --search-snapshot <dir>` renders only the search screens; `--search-bench [300,10000,100000]` prints the A/B table (time it in a Release build, Debug is slower).
- Questions: `--ask-bench tuning` while changing the prompt, retrieval or checks, `--ask-bench final` only for a number you report (never tune on it). Read the statements it prints: a pattern can call a false sentence right.
- Who said what: `docs/voice-evaluation.md` (`--selftest --voice-eval listen|score --split validation`). Change a threshold in `VoiceDecider.Tuning` only with those numbers in hand, tuned on `validation`, never on `test`. `Sotto --meetings --compare-voices [id]` runs the old and new method on a kept recording, read-only.
- By hand: `scripts/practice.sh [--empty] [--dark|--light] [--no-model] [--meeting]` opens a copy of the Debug build on made-up data, behind the other windows, with its own bundle id (`Practice.swift`). It records nothing and never touches the user's history, Keychain or settings. New Meeting plays a made-up one for a minute and a half (`PracticeMeeting.swift`) through the real live names, and the read-aloud sheet only runs its clock. "Shed roof" has a silent recording: its first Try Again fails, the second works, and it can be told apart again. Quit it with the `kill <pid>` it prints. Anything new that reads the Mac or the user's data needs a `Practice.isOn` guard.
- Live names: `--selftest --voice-eval live --split validation [--situation "mixed"] [--real-time]` simulates calls against a clock, and `--voice-eval same` checks that following a recording gives what hearing it whole gives (a frame or two of rounding is normal). Time things in a Release build: Debug is about four times slower.
- `--selftest --practice-snapshot <dir>` renders the practice data: tabs, search and a person at 780 and 1500 points (light) and 940 (dark), empty and live screens in light. `PracticeDriver.swift` lets a script read and choose menus, press buttons and dump what VoiceOver reads in the practice copy without bringing it forward. Do not open its confirmation dialogs while somebody uses the Mac: they can bring it to the front.
- UI checks: no browser tool. Use `--snapshot` and read the PNGs. Renders are light mode and offscreen; the sidebar material and toolbar do not appear in them.
- Test speech: `say -v Samantha -o file.aiff "..."` works as `--audio` input.

## Rules

- Never log what the user said. FluidAudio logs transcripts at debug and info level, so `AppModel` caps `AppLogger.minimumLevel` at `.warning`; keep it.
- Never censor the user's words. `Cleaner.censors` rejects a cleanup that drops or masks swearing; keep it when changing the cleanup prompt. Both cleanup styles (Tidy, Rewrite) share `Cleaner.commonRules`.
- `raw_text` is never overwritten. Dictionary fixes and cleanup only ever produce `clean_text`.
- The self test never opens the real Keychain, history or settings (it uses its own defaults suite). `Sotto --learn` does (like a normal launch), and refuses to write if existing history is unreadable.
- Voice prints are biometric data: sealed on disk, never logged, never in an export. Prints are only compared when `VoiceSample.model` matches; a new embedding model needs a new name. Forgetting or deleting a person also clears their prints in past meetings (`Store.forgetVoices`).
- Live names (`LiveSession`, `LiveNamer`, `LiveEar`) are on the side: they read the journals from disk and are never saved, except what the user answered (`Details.liveNames`, used once by `useLiveNames`). Nothing in the recording path may wait for them. If a step fails, `finishFollowing` returns nil and the whole recording is heard again.
- With the owner's voice unknown and several voices at the microphone, nobody is "me" (`Details.askMe`). Do not guess.
- A name from words, the calendar or who is left is only ever a `NameSuggestion`. `Store.splitSegments` refuses a cut that changes a word.
- Speech that could not be transcribed goes into `Meeting.Details.missed`, and the recording stays while it is there. Never skip a stretch without that.
- FluidAudio is pinned in `project.yml` to the version the voice numbers were measured with. A new version needs a new `score` run first.
- Markdown copies: `exportMarkdown` only replaces or removes a file it wrote for that meeting and that nobody edited (`Meeting.Export`). Call `recognizeExport` before changing a meeting.
- Meeting audio lives in `meetings/`, not `audio/`: the dictation sweep deletes anything in `audio/` that no dictation row points to.
- Reading other apps' data (Wispr Flow `flow.sqlite`, `~/.claude`) is read-only. Do not leave copies of it on disk.

- The search index (`SearchIndex`, `SearchCore`) lives in memory only: never write it, a query or a result to disk or a log. It follows the Store's four lists by itself (`didSet` calls `refreshIndex`), so code that changes them needs no search wiring.

- Answers from meetings (`MeetingAsker`): the model never decides what is shown. `AskEvidence` picks the lines, `AskCheck` refuses statements their lines do not back. Loosen neither to get more answers: no answer beats a made-up one. Questions and answers are never saved or logged.
- `PeopleBook` decides which names are one person (Directory name, spellings, former names, the owner's name). Compare people through it, not by name. A guessed name (`Meeting.NameSource.suggested`) reaches the index only as `SearchHit.guess`.
- Giving, merging or taking away names uses `MeetingController.samePerson` instead: a former name counts, a misheard spelling does not, or two people get joined.
- Lines of a voice too short to judge are listed in `Details.unsure`. Whatever shows, searches, shares or summarizes a transcript takes its lines through `Meeting.marked`, which puts them under a speaker called "Someone" with the name as a guess. Changing lines uses the plain segments.
- A forgotten voice leaves its key in `Details.lostVoices`, and its name in `Details.forgottenNames` while a meeting is unfinished. Whatever teaches a voice has to respect both.
- `Cleaner.clean` interrupts `Cleaner.stream`. Anything else that writes at length should use `stream`, so a dictation never waits.

## Running app

- The user runs the Debug build from `build/Build/Products/Debug/Sotto.app`. Rebuilding while it runs is fine; relaunch to pick up changes.
- The app reads the dictionary at launch. Quit it (`osascript -e 'tell application id "app.sotto.Sotto" to quit'`) before `Sotto --learn`, then `open` it again.

## Gotchas

- Key presses in a self test must be built from a `CGEvent`. A hand-made `NSEvent.keyEvent` confuses Command-G with Shift-Command-G in SwiftUI.
- `.task` results never reach a view rendered with `SelfTest.render`, which blocks the main actor. Use `stage`, `await` a sleep, then `capture`.
- `Meeting.Details` and `VocabularyTerm` are sealed as JSON. A new field must be optional (or decoded with `decodeIfPresent`), or everything saved before it stops loading.
- Call detection (`CallApps.usingMicrophone`), echo removal on the meeting microphone and the calendar cannot be self tested: they need a real call.

- Wispr Flow's database is WAL. A read-only open fails while Wispr Flow is closed (no `-shm`), so the miner falls back to `immutable=1`.
- `NSSpellChecker` accepts capitalized words macOS learned from the user ("Zedi"), so everyday-word checks use the lowercase form plus `/usr/share/dict/words` and `propernames`.
- `.fixedSize(horizontal: false, vertical: true)` on text outside a ScrollView inflates the window's minimum height.
