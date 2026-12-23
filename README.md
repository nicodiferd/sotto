# Sotto

Private voice dictation for macOS. Hold a shortcut, speak, and clean text is copied to the clipboard and pasted at the cursor. Speech recognition and grammar cleanup both run on this Mac. Every dictation is kept in an encrypted, searchable history, with the original transcript stored next to the corrected one.

*Say it quietly. Keep it all.*

## Models (Hugging Face)

| Job | Model | Runtime |
|---|---|---|
| Speech to text | [`FluidInference/parakeet-tdt-0.6b-v3-coreml`](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) (NVIDIA Parakeet TDT 0.6b v3, 25 European languages, about 0.5 GB) | CoreML through [FluidAudio](https://github.com/FluidInference/FluidAudio) |
| Grammar cleanup | [`mlx-community/Qwen3.5-4B-MLX-4bit`](https://huggingface.co/mlx-community/Qwen3.5-4B-MLX-4bit) (about 3 GB), the 2B build for speed, or [`mlx-community/Qwen3.6-35B-A3B-4bit`](https://huggingface.co/mlx-community/Qwen3.6-35B-A3B-4bit) (about 20 GB, for Macs with 48 GB of memory or more) for the sharpest rewrites and word packs | MLX through [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) |
| Dictionary words | [`FluidInference/parakeet-ctc-110m-coreml`](https://huggingface.co/FluidInference/parakeet-ctc-110m-coreml) (about 100 MB), only once your dictionary has words | CoreML through FluidAudio's vocabulary boosting |
| Who talks when, in meetings | [`FluidInference/nemotron-3-diarization-coreml`](https://huggingface.co/FluidInference/nemotron-3-diarization-coreml) (about 190 MB, a Core ML build of NVIDIA's Nemotron 3 Diarization, OpenMDW 1.1) | CoreML through FluidAudio |
| What a voice sounds like | [`FluidInference/speaker-diarization-coreml`](https://huggingface.co/FluidInference/speaker-diarization-coreml) (about 20 MB, modified Core ML builds of pyannote Community-1 with WeSpeaker embeddings and BUT Speech@FIT PLDA, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)) | CoreML through FluidAudio |

Models download once on first use. After that Sotto makes no network requests.

## Install

Download `Sotto-<version>.dmg` from the [latest release](https://github.com/nicodiferd/sotto/releases/latest), open it and drag Sotto to Applications. It needs an Apple Silicon Mac with macOS 14.2 or later. The download is signed and notarized, so it opens like any other app, with no Xcode and no developer account.

On first launch Sotto asks for the microphone and Accessibility, and downloads its models from Hugging Face (about 3.5 GB in total). Recording a meeting asks once more, for system audio.

## Build from source

Requires Apple Silicon, macOS 14.2 or later, Xcode with the Metal toolchain, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
```

```bash
xcodebuild -project Sotto.xcodeproj -scheme Sotto -configuration Debug -derivedDataPath build -destination 'platform=macOS,arch=arm64' -skipMacroValidation -skipPackagePluginValidation build
```

```bash
open build/Build/Products/Debug/Sotto.app
```

Or open `Sotto.xcodeproj` in Xcode and press Run. The project signs with the local "Apple Development" identity so macOS remembers the permissions between builds. Set `DEVELOPMENT_TEAM` in `project.yml` to your own team ID first.

## First run

The dashboard opens with a setup checklist:

1. **Microphone**: click Allow.
2. **Paste at the cursor**: click Allow, then enable Sotto under System Settings, Privacy & Security, Accessibility. Without it Sotto still copies to the clipboard.
3. **Speech model**: downloads automatically.
4. **Polish model**: click Download (about 3 GB). Until it is ready, dictations are delivered as transcribed.

## Using it

| Action | Default |
|---|---|
| Dictate | Hold `⌃⌥Space`, speak, release |
| Cancel a recording | `Escape` |
| Paste the last dictation again | `⌃⌥V` |
| Copy a recent dictation | Menu bar icon, Recent |

Hold the shortcut to talk and let go to finish, or tap it twice to record hands-free and tap once more to finish. Shortcuts and the microphone are in Settings.

### Music pauses while you talk

When you start dictating, Sotto pauses Spotify or Apple Music if it is playing, and resumes it when you stop (also on cancel). A player that was already paused stays paused, and taps shorter than a third of a second never touch playback. macOS asks once for permission to control each player; open the player and click Check under Settings, While dictating, to answer that up front. Turn it off with "Pause Spotify and Music while I dictate".

### Dictionary

The Directory tab holds the people, companies, software and terms you mention that a speech model would not know, each with the ways Sotto has misheard it ("Zedi", misheard as "Zeti"). Survey This Mac finds the software you work with (apps, Homebrew tools, project dependencies; names only, nothing leaves the Mac) and suggests the words that go with each. In History, Correct lets you fix a dictation by hand, and Sotto offers to remember each word you changed. Every dictation goes through three layers:

1. **Listening.** A second small model listens for your dictionary words in the same audio, and a transcript word is swapped for a dictionary word only when the audio supports it. Needs the 100 MB model above, downloaded the first time your dictionary has words. Turn it off under Settings, Dictionary.
2. **Spelling rules.** Misheard spellings are rewritten to your spelling, as whole words, in any letter case. Names that are not everyday English also get their capitals fixed ("zedi" becomes "Zedi"); lowercase terms never lower a capital.
3. **Cleanup hint.** The cleanup model is shown the dictionary words that the dictation probably mentions (closest spellings only, never everyday-word look-alikes) and told to use your spelling.

The original transcript is still stored untouched; the corrected text is what gets pasted. After adding a word, **Polish Again** in History re-applies the dictionary to an old dictation.

**Learn from My Data** (toolbar of the Dictionary tab) builds the list for you. It reads, on this Mac and read-only:

- **Wispr Flow**: your Wispr Flow dictionary and the text of your dictations (`~/Library/Application Support/Wispr Flow/flow.sqlite`).
- **Sotto history**: your dictations, plus the speech model's own mistakes in them, which become misheard spellings of the word they were meant to be.
- **Claude Code conversations**: the prompts you wrote (`~/.claude/history.jsonl` and `~/.claude/projects`). Tool output, subagent prompts, pasted blocks, compaction summaries and pasted lists are skipped, and a word counts once per session.
- **Project folder names**: repositories under a folder you choose (default `~/Developer`).

The same from the terminal (quit Sotto first, it reads the dictionary at launch):

```bash
build/Build/Products/Debug/Sotto.app/Contents/MacOS/Sotto --learn --dry-run
build/Build/Products/Debug/Sotto.app/Contents/MacOS/Sotto --learn --skip "word,other" --add "Railway; gstack=G stack"
```

`--dry-run` only lists; without it the recommended words are added, minus `--skip`, plus `--add` entries (misheard spellings after `=`).

It suggests words that are not everyday English and that you said or wrote often enough, with the best spelling it found (dictation formatting beats lazy lowercase typing; deliberate mixed case such as "SimpleFIN" wins). Rare spellings sitting next to a far more common word ("Zeti" next to "Zedi") are offered as misheard spellings instead of new words. Recommended words are ticked; nothing is added until you click Add.

## Meetings

Open Meetings and click Start Meeting when a call begins (or use Start Meeting in the menu bar). Sotto records two things until you click Stop Meeting: your microphone, and what the Mac is playing, which is everyone else on the call. It works with any app (Discord, Zoom, Meet in a browser), with no bot joining the call. The menu bar icon shows the recording symbol the whole time.

- **Live transcript, with names.** Each sentence appears a moment after it is said. A name follows once Sotto is sure of the voice, usually within ten seconds; until then it says Speaker 2, or nothing yet. Click a speaker to say who it is, and the name goes to everything that voice said and will say. A dictation during the meeting goes first, and the recording never waits for names. When the meeting ends Sotto goes over everything once more and may correct a name, but never one you typed. Settings, Meetings can turn live names off.
- **Who said what.** Sotto tells people apart by voice, not by where the sound came from: two people in your room are two people, and a change of speaker in the middle of a sentence is cut there. "Me" is whoever matches your own voice, which Sotto learns from your dictations (numbers only, encrypted; Settings, Meetings turns it off; Forget there does both). Settings also lets you read a short text aloud, so it knows your voice right away. Until it does, a single voice at your microphone counts as you, and when there are several, Sotto asks once which one is yours.
- **Names.** New Meeting asks who is joining (optional). Names are a hint, not a limit. A voice Sotto is sure of is named and marked "Recognized by voice"; when it is only guessing, from the voice or from someone saying a name, it asks "Is this Dana?" and changes nothing until you answer. Naming a voice remembers it for the next meeting, and offers to name the same voice in earlier ones.
- **Fixing it.** Click a name in the transcript to change who said that part, one line of it, or everything by that voice. When somebody says too little to judge the voice by, those lines are shown as "Someone, maybe Dana" after the voice they sound most like: click to confirm or change it. Until then they are a guess: marked in search and answers, listed as "Maybe" on Dana's page, and never one of Dana's tasks. The Voices card names, merges and undoes; a correction also corrects what Sotto learned. The Directory shows whose voice is known, and Forget Voice removes it, also from past meetings (backups keep it until they rotate out, and the copy from before 0.3.0 until you delete it). While a recording is kept (Settings, Meetings, Meeting recordings), its voices can be told apart again. Single lines you said are yours stay yours; a voice you confirmed as yours can lose a line that turns out to be somebody else's. A name you gave stays with its voice; when that voice is no longer clear, the name comes back as a question.
- **Calls on speakers.** What the Mac plays is removed from your microphone (Apple's echo removal), so the others' words are not labelled as yours. Turn it off in Settings, Meetings if your side sounds cut off.
- **Notes.** When the meeting ends, the polish model writes a summary, decisions, action items and open questions from the transcript. They are written again on their own when you name someone after the meeting, and Write Again does it on demand. Notes use your name from Settings, Meetings, and your dictionary's spellings. They come from a small local model reading a speech transcript: check anything that matters against the transcript below them. Without the polish model there are no notes, only the transcript.
- **Offer to record.** When a call app (Zoom, Teams, Discord, Slack, FaceTime, Webex, Signal, Telegram and others) starts using the microphone, or a browser uses it and plays sound at the same time, a small panel asks whether to record it (Record, Not Now, Never for This App), and asks again when the call ends. Sotto never starts a recording on its own. With Use my calendar on (Settings, Meetings), the panel and New Meeting are filled in with the event's title and attendees, and a meeting with a call link is offered a minute before it starts. The calendar is read on this Mac only.
- **Sharing.** Copy for AI puts the notes and the full named transcript on the clipboard as Markdown, ready to paste into an assistant; Save as Markdown writes the same to a file. In Settings, Meetings you can choose a folder (a notes vault, for example) that every finished meeting is saved to on its own. That copy is a plain, unencrypted file. Each meeting has one: when a name or the title changes, Sotto replaces the file it wrote, unless you edited it, and then it leaves yours alone and writes a new one. A file from 0.2.0 that Sotto does not recognize as its own stays next to it. Deleting a meeting, or everything, does not delete these copies. From the terminal: `Sotto --meetings --markdown [id]`.
- **Permission.** The first meeting makes macOS ask to let Sotto record system audio. If you decline, the call side stays silent: allow Sotto under System Settings, Privacy & Security, Screen & System Audio Recording (the "System Audio Recording Only" list). Sotto never records the screen.
- **Use headphones when you can.** On speakers the microphone hears the call too. Sotto recognizes the other side's voices on your microphone and hides those lines, but headphones give a cleaner transcript.

Meetings follow the same rules as dictation: a row exists before any audio is captured, both sides are flushed to encrypted journals every second, each sentence is saved as soon as it is transcribed, and a meeting cut short by a crash is finished from its journals on the next launch, once the speech model is loaded. Speech that could not be transcribed is never skipped silently: the meeting says so, keeps its recording and has a Try Again button. A microphone that drops out, for example while a headset is switched, is started again until it works, and the meeting shows while it is gone. Meeting audio follows the audio retention setting unless Meeting recordings says otherwise.

## Search

Search in the sidebar (Shift-Command-F from any tab) looks through everything at once: dictations in both versions, every line said in a meeting, notes, titles, people and the Directory. History and Meetings have the same search for their own lists.

- Type words in any order. Put them in quotation marks to find them together, as said. Letter case and accents do not matter, and results appear while you type.
- Who said a line counts: "Dana budget" finds what Dana said about the budget.
- Close spellings and names that sound alike are listed below the exact results and marked, including the misheard spellings in your Directory.
- Narrow it down by kind, by who said it, or by date. Filters also work without words.
- Up and Down move through the results while you type. The one you pick opens at that exact line; Command-G and Shift-Command-G go to the next and previous match.

The index of your words is built in memory when Sotto starts and is never written to disk. Deleted text leaves it at once.

### Ask your meetings

Type a question in Search and press Return: "What did Dana say about pricing?", "What is still open from the hiring review?", "What did we decide last week?". The cleanup model writes a short answer on this Mac, and under each statement are the lines it rests on. Up and Down open them, at the exact line.

- Sotto picks the lines, and checks every statement against them: a statement without a real line, with a number nobody said, or credited to someone who did not say it is not shown. The model then looks at each one a second time.
- When your meetings do not answer the question, it says so and shows the closest lines.
- A statement is marked uncertain when the speaker has no name yet or is only a guess, or when something was asked in a meeting and may have been settled later. It is still a small model reading a speech transcript: open the line before you rely on it.
- Without the cleanup model, or while it loads, you get the closest lines and the reason.
- A dictation always goes first: it interrupts an answer, which starts over afterwards. Escape stops one.
- Questions and answers are kept in memory only.

## People

Everyone in your meetings has a page: the round arrow beside a person in the Directory, a name in a transcript (Open Dana's Page), a name in a search result or an answer, or Command-I. Your own is Your Page in the Directory's toolbar.

- **Said** is what they said, newest first, with a search of its own. **Meetings** tells being heard from being listed, or only invited in the calendar. **About Them** is what others said about them by name. Everything opens at its line; Command-[ goes back.
- **Action Items** are theirs only when the notes list them under their name, or when they say "I will" themselves. Tick one off with its box or Command-D. The tick is saved with the meeting, encrypted, and stays when the notes are written again; an item whose wording changed a lot, or that has another number, shows as open again.
- A voice Sotto is only guessing is marked Maybe, and an answer that rests on one is marked uncertain.
- Two people with the same first name each have a page. Lines that only say the first name are left out, and the page says so. Someone you rename in the Directory keeps the meetings that still say the old name.

## Where your data lives

`~/Library/Application Support/Sotto/`

- `sotto.sqlite`: history and dictionary. Transcript text and every dictionary word are AES-256-GCM encrypted before they are written; the file contains no readable speech.
- `meetings/`: encrypted meeting audio, two files per meeting (microphone and call), deleted by the same retention setting. Titles, names, notes and transcripts are in `sotto.sqlite`, encrypted like everything else.
- `audio/`: encrypted recordings, flushed to disk every second while you speak. By default a recording is deleted as soon as its text is saved. Cancelled or failed recordings are kept for 7 days so they can be transcribed from History.
- `backups/`: rolling encrypted snapshots (default location, changeable in Settings). They hold text, not recordings of meetings. After a restore, recordings of meetings it does not know are kept for 7 days, or as long as Meeting recordings says. What a restore replaced is kept as `pre-restore-` and rotates out like the others.

The encryption key is a generic password in your login Keychain ("Sotto encryption key"). Settings, Backups, Recovery key shows it so you can save it in a password manager. Without that key, backups cannot be read on another Mac.

The encryption protects the files, the backups and other accounts on the Mac. It does not protect against software that runs as you: that can also start `Sotto --meetings` and read your meetings in plain text, which is what the command is for.

### Going back to 0.2.0

Opening 0.2.0 again on the same history deletes the recordings of finished meetings that Meeting recordings kept, because it does not know that setting and follows the one for dictations. The transcripts stay. Meetings and people it saves again lose what only 0.3.0 knows, such as learned voices and ticked action items.

So before the first launch of 0.3.0 changes anything, Sotto writes one snapshot of your history, `before-3-<date>.sqlite`, in the backup folder. It never rotates out: Settings, Backups shows it and can delete it. To go back:

1. Quit Sotto and copy `~/Library/Application Support/Sotto` somewhere else, for the recordings and everything added since.
2. Open 0.2.0. Its restore list only shows names that start with `sotto-`, newest first, so give a copy of the snapshot such a name and a new date, then restore it under Settings, Backups:

   ```bash
   cp before-3-<date>.sqlite sotto-before-3.sqlite && touch sotto-before-3.sqlite
   ```

## Nothing is lost

- A history row is committed before the microphone starts.
- Audio is written to the encrypted journal while recording, so a crash or force quit loses at most the last second.
- The raw transcript is committed before cleanup runs, and cleanup never overwrites it.
- On the next launch, anything unfinished is transcribed from its journal and appears in History marked Recovered.
- Swearing is yours to keep. The cleanup model is told to leave it spelled out, and an edit that drops or masks a swear word you said is thrown away in favor of the original.
- Cleanup has two strengths, chosen in Settings or the menu bar: Tidy fixes punctuation, grammar and filler and keeps your wording; Rewrite also untangles sentences you tripped over, keeping every fact and your tone.
- Cleanup output is checked before use. If the model answers instead of editing, adds text, or summarizes, Sotto delivers the original.

## Making a download for other Macs

`scripts/release.sh` builds a Release copy, signs it with a Developer ID certificate, packs it into a DMG, has Apple notarize it and staples the result. The DMG in `dist/` opens on any Apple Silicon Mac with macOS 14.2 or later: no Xcode, no developer account. The one-time setup (certificate and notarization credentials, both kept in the Keychain) is described at the top of the script.

```bash
scripts/release.sh              # signed and notarized
scripts/release.sh --unsigned   # test the script without a certificate
scripts/release.sh --publish    # also attach the DMG to a GitHub release
```

The build goes to `build/release`, so the Debug app you run from `build/` is left alone.

## Self test

Runs the storage, encryption, journal, backup and guardrail checks on a throwaway folder and key. It never reads the real history or Keychain.

```bash
build/Build/Products/Debug/Sotto.app/Contents/MacOS/Sotto --selftest
```

Add `--audio <file>` to transcribe a recording and simulate crash recovery, and `--polish` to load the cleanup model and run sample edits (including dictionary hints). Developer extras:

- `--audio <file> --vocab "Zedi,Grafana"` transcribes the file with and without listening for those words.
- `--polish --polish-text "first text|second text"` cleans the given texts and prints the results.
- `--mine` prints what Learn from My Data would suggest from this Mac's Wispr Flow, Claude Code and project folders (not Sotto's history: the self test never opens the real Keychain).
- `--snapshot <folder>` renders the Meetings, Dictionary, Settings and Home tabs and the Learn review list to PNG files.
- `--only safety` runs only the checks on recordings, backups and exported files.
- `--search-snapshot <folder>` renders only the search screens. `--search-bench [300,10000]` compares the search with the one it replaced and with SQLite's full text search on made-up data (add 100000 for the largest size, which takes about a minute).
- `--practice-snapshot <folder>` renders the tabs, search and a person's page on made-up data in a small and a large window (light) and a usual one (dark), and the empty and live screens. `scripts/practice.sh` opens a copy of the app on the same data to click through, next to your own Sotto and without touching it.
- `--person-snapshot <folder>` renders the pages of people in light and dark.
- `--ask-bench tuning|final [--ask-noise <folder>]` asks made-up questions with known answers and marks the results (needs the cleanup model); `--ask-live` checks that a dictation interrupts an answer; `--ask-snapshot <folder>` renders the answer screens in light and dark.
- `Sotto --meetings` (not a self test: it reads the real history) lists recorded meetings; `--notes` or `--transcript` prints the newest one, and `--draft-notes --with "Ana"` writes its notes again and prints them without saving. `--compare-voices` shows who said what by the method up to 0.2 and by voice, side by side, for a meeting whose recording is kept.
- `--meeting <call audio> [--meeting-mic <file>] [--people "Ana, Ben"]` runs audio files through the meeting pipeline as an interrupted meeting: journals, recovery, transcript, voices and, with `--polish`, notes. It does not exercise live capture of system audio; that needs a real call.
- `--voice-eval` compares ways of telling people apart on public recordings: see [docs/voice-evaluation.md](docs/voice-evaluation.md).

## Not in this version

- Languages outside Parakeet v3's 25 European languages (no Chinese, Japanese, Korean, Arabic or Hindi).
- Live text while speaking: transcription happens when you stop.
- A "do not save this dictation" mode.
- Meetings: no audio playback. When two people talk at the same moment, the speech model writes down one of them.
- Notarized distribution. This is a local build for personal use.

## License

MIT, see `LICENSE`. The speech and language models are downloaded from Hugging Face under their own licenses, listed on each model's page.
