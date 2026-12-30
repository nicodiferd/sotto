# Sotto

Private voice dictation for macOS. Hold a shortcut, speak, and clean text is copied to the clipboard and pasted at the cursor. Speech recognition and grammar cleanup both run on this Mac. Every dictation is kept in an encrypted, searchable history, with the original transcript stored next to the corrected one.

*Say it quietly. Keep it all.*

![Home on made-up data: the first line says that Sotto is ready, below it the last dictation and what is yours to do](docs/pictures/home.png)

Everything in the pictures is made up. What is new in this version: [release notes](docs/releases/0.4.2.md). How well it works: [numbers](docs/numbers.md).

## Models (Hugging Face)

| Job | Model | Runtime |
|---|---|---|
| Speech to text | [`FluidInference/parakeet-ultra-coreml`](https://huggingface.co/FluidInference/parakeet-ultra-coreml) (Parakeet v3 trained further, about 0.6 GB, CC BY 4.0). [`parakeet-tdt-0.6b-v3-coreml`](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml), the model up to 0.3, is used until it is downloaded and when "Better speech model" is off | CoreML through [FluidAudio](https://github.com/FluidInference/FluidAudio) |
| Grammar cleanup | [`mlx-community/Qwen3.5-4B-MLX-4bit`](https://huggingface.co/mlx-community/Qwen3.5-4B-MLX-4bit) (about 3 GB), the 2B build for speed, or [`mlx-community/Qwen3.6-35B-A3B-4bit`](https://huggingface.co/mlx-community/Qwen3.6-35B-A3B-4bit) (about 20 GB, for Macs with 48 GB of memory or more) for the sharpest rewrites and word packs | MLX through [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) |
| Directory words | [`FluidInference/parakeet-ctc-110m-coreml`](https://huggingface.co/FluidInference/parakeet-ctc-110m-coreml) (about 100 MB), only when "Better at Directory words" is off | CoreML through FluidAudio's vocabulary boosting |
| Who talks when, in meetings | [`FluidInference/nemotron-3-diarization-coreml`](https://huggingface.co/FluidInference/nemotron-3-diarization-coreml) (about 190 MB, a Core ML build of NVIDIA's Nemotron 3 Diarization, OpenMDW 1.1) | CoreML through FluidAudio |
| What a voice sounds like | [`FluidInference/speaker-diarization-coreml`](https://huggingface.co/FluidInference/speaker-diarization-coreml) (about 20 MB, modified Core ML builds of pyannote Community-1 with WeSpeaker embeddings and BUT Speech@FIT PLDA, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)) | CoreML through FluidAudio |

Models download once on first use. After that Sotto makes no network requests.

## Install

Download `Sotto-<version>.dmg` from the [latest release](https://github.com/nicodiferd/sotto/releases/latest), open it and drag Sotto to Applications. It needs an Apple Silicon Mac with macOS 14.2 or later. The download is signed and notarized, so it opens like any other app, with no Xcode and no developer account.

On first launch Sotto asks for the microphone and Accessibility, and downloads the speech model from Hugging Face (0.6 GB). As soon as that is there you can dictate. The cleanup model (3 GB) comes when you click Download, and the voices for meetings (0.2 GB) with the first meeting. Recording a meeting asks once more, for system audio.

When something is in the way, Home says what and what to do:

- **Accessibility cannot be allowed**, for example because a company manages the Mac. Hold `⌃⌥Space` (Control and Option alone need Accessibility) and paste with Command-V: the text is on the clipboard. Just Copy on that line settles it.
- **Too little room.** Sotto looks before a download and names both numbers.
- **The network blocks huggingface.co**, or is cut off in the middle. Use another network once and click Try Again. Afterwards Sotto needs no network.
- **Coming from another Mac.** Settings, Privacy, Move my words to another Mac: see [Taking your words along](#taking-your-words-along).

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

Home shows one line at a time for what is still missing, with the link that mends it under it (and "and 2 more" when other things wait behind it):

1. **Microphone**: click Allow.
2. **Paste at the cursor**: click Allow, then enable Sotto under System Settings, Privacy & Security, Accessibility. Without it Sotto still copies to the clipboard.
3. **Speech model**: downloads automatically.
4. **Cleanup model**: click Download (about 3 GB). Until it is ready, dictations are delivered as heard.

## Using it

| Action | Default |
|---|---|
| Dictate | Hold Left `⌃⌥` or `⌃⌥Space`, speak, release |
| Cancel a recording | `Escape` |
| Stop a text that is still being worked on | `Escape`: what was heard stays in History, nothing is pasted. Once the pill says "Esc: paste as heard" it does that instead |
| Paste the last dictation again | `⌃⌥V` |
| Swap the text just pasted for exactly what you said, and back | `⌃⌥Z`, within a minute |
| Finish, paste and press Return | `⌃⌥Return` while dictating |
| Copy a recent dictation | Menu bar icon, Recent |

Hold the shortcut to talk and let go to finish, or tap it twice to record hands-free and tap once more to finish. Shortcuts and the microphone are in Settings.

### At the cursor

Each of these has a switch, and off is what 0.3.0 did.

- **Fits the sentence.** Sotto looks at the text around the cursor and adds a missing space, starts with a small letter in the middle of a sentence (only words that begin sentences all day; anything that may be a name keeps its capital) and leaves out the full stop when text follows. Code, paths and addresses stay as they are.
- **Names on screen.** Names and unusual words in the window help to spell this one dictation.
- **Knows whether it arrived.** The pill says Pasted only when the app took the text. When you switched to another app, or a panel such as Spotlight has taken the keyboard, nothing is pasted: the text waits on the clipboard. The same goes for a password field and for a list in the Finder. In doubt it is pasted. After a paste your own clipboard comes back (Settings, Dictation, Pasting, to leave the dictation there instead). The text is for this Mac only and marked for clipboard history apps to skip.
- **Learns from your fixes.** Correct a word right after a paste and Sotto notices. It becomes a proposal in the Directory. The same fix in two different dictations is learned by itself, unless the old word is one you use, and stands in the Directory with a way back. Not in terminals: what is typed there cannot be read back. Days, months, numbers and ordinary words teach nothing.
- **"Send it"** (off): at the very end and after a pause, in the apps you pick, presses Return once the text has arrived.

What Sotto reads stays in memory and is dropped after the paste, or a minute later when it learns from your fixes. It never reads password fields, password managers, or apps you add to the list. `Sotto --probe-app` prints what the app in front lets it see, as yes, no and lengths.

### The pill

- **A pill that tells the truth.** It stays dim until the microphone delivers sound, says "Not hearing you" with the microphone's name after 3 seconds of silence, and ends with what happened: Pasted, Pasted as heard (cleanup did not run), or Copied with the key to press. Point at it for its buttons: finish and cancel while recording, Undo, What I said and Fix after a paste. Drag it anywhere; it remembers the place per display. Look (Classic or Bold), size and place are in Settings, Pill.
- **A cancel can be taken back.** Escape on a recording of more than 30 seconds asks first. After any cancel the pill offers Undo for a few seconds and the menu bar for a minute.
- **Slow cleanup.** After 3 seconds of "Cleaning up" the pill says "Esc: paste as heard", and Escape then pastes the text without waiting for the model.
- **Microphones.** One that is unplugged, switched or stops delivering is replaced by another and the recording goes on. The pill names the new one once it delivers, and when there is no other it says that nothing is recorded. Settings, Sound, can hold your order (the first connected one is used) and has a check that reads two sentences with each and shows which hears best.
- **Fix Last** (Control-Option-E): the last dictation in a small window. Fix a word, press Return: the text is corrected where it was pasted, and the changed word is offered as a lesson. Fix Last, Undo and What I said find exactly the text Sotto pasted and change only that, within a minute. Where that is not possible (a terminal, a text changed since, another app in front) the new text is copied and the pill says so.
- **Words while you talk** (on; drop it on the What's new page if it distracts you): the last two lines of what was heard so far, above the pill. What is pasted comes from the full pass at the end.
- **Off until you turn them on** (Settings, Pill): edit by voice (select text, hold the key, say "shorter" or "make it a list"; an instruction begins like one, and any other sentence is written over the selection as always; up to 6,000 characters, and only over the selection you spoke about; Control-Option-D asks for a draft), and the quick note (Control-Option-N: tap for the window, hold to talk into a fresh note; notes are sealed like everything else, in backups, and found by Search). An edit by voice keeps the text it replaced in History, next to what you said and the result.

### Music pauses while you talk

When you start dictating, Sotto pauses Spotify or Apple Music if it is playing, and resumes it when you stop (also on cancel). A player that was already paused stays paused, and taps shorter than a third of a second never touch playback. macOS asks once for permission to control each player; open the player and click Check under Settings, Sound, to answer that up front. Turn it off with "Pause Spotify and Music while I dictate".

### Symbols, line breaks and times

Say them as you would read them out, and they are typed: "double dash dry dash run" gives `--dry-run`, "source slash index dot ts" gives `source/index.ts`, "all caps database underscore URL" gives `DATABASE_URL`, "camel case user name" gives `userName`, "jane dot doe at example dot com" gives `jane.doe@example.com`, "port fifty four thirty two" gives `port 5432`. "New line", "new paragraph", "question mark", "open quote" and "close quote" work too, with cleanup on or off. In a terminal, an editor or an AI app a symbol word nearly always counts; elsewhere only inside addresses, file names and times, so "a dash for the door" and "a new line of products" stay words.

### Directory

The Directory tab holds the people, companies, software and terms you mention that a speech model would not know, each with the ways Sotto has misheard it ("Kedi", misheard as "Keti"). Add My Apps finds the software you work with (apps, Homebrew tools, project dependencies; names only, nothing leaves the Mac) and suggests the words that go with each. In History, Fix lets you change a dictation by hand, and Sotto offers to remember each word you changed. Every dictation goes through three layers:

1. **Listening.** Words that look and sound like one of your Directory words are compared with it: how close the two are, how sure the speech model was, and whether what it wrote is plain English. A clear case is swapped. A doubtful one ("drizzle" or "Drizzle"?) may go to the cleanup model as a question, which can only pick one of the two. Turn it off under Settings, Directory. With the switch "Better at Directory words" off, the way up to 0.3 is used: a second small model (100 MB) that listens for the words in the same audio.
2. **Spelling rules.** Misheard spellings are rewritten to your spelling, as whole words, in any letter case. Names that are not everyday English also get their capitals fixed ("kedi" becomes "Kedi"); lowercase terms never lower a capital.
3. **Cleanup hint.** The cleanup model is shown the Directory words that the dictation probably mentions (closest spellings only, never everyday-word look-alikes) and told to use your spelling.

The original transcript is still stored untouched; the corrected text is what gets pasted. After adding a word, **Clean Up Again** in History applies the Directory again to an old dictation. One you corrected by hand keeps your text: the new one is shown beside it, to take or leave.

**Find My Words** (toolbar of the Directory tab) builds the list for you. It reads, on this Mac and read-only:

- **Wispr Flow**: your Wispr Flow dictionary and the text of your dictations (`~/Library/Application Support/Wispr Flow/flow.sqlite`).
- **Sotto history**: your dictations, plus the speech model's own mistakes in them, which become misheard spellings of the word they were meant to be.
- **Claude Code conversations**: the prompts you wrote (`~/.claude/history.jsonl` and `~/.claude/projects`). Tool output, subagent prompts, pasted blocks, compaction summaries and pasted lists are skipped, and a word counts once per session.
- **Project folder names**: repositories under a folder you choose (default `~/Developer`).

The same from the terminal (quit Sotto first, it reads the Directory at launch):

```bash
build/Build/Products/Debug/Sotto.app/Contents/MacOS/Sotto --learn --dry-run
build/Build/Products/Debug/Sotto.app/Contents/MacOS/Sotto --learn --skip "word,other" --add "Railway; gstack=G stack"
```

`--dry-run` only lists; without it the recommended words are added, minus `--skip`, plus `--add` entries (misheard spellings after `=`).

It suggests words that are not everyday English and that you said or wrote often enough, with the best spelling it found (dictation formatting beats lazy lowercase typing; deliberate mixed case such as "SimpleFIN" wins). Rare spellings sitting next to a far more common word ("Keti" next to "Kedi") are offered as misheard spellings instead of new words. Recommended words are ticked; nothing is added until you click Add.

**Learn from My Sent Mail** (same menu) reads the mail you sent, once, from a file you choose: a .zip or .mbox from Google Takeout, a mailbox exported from Apple Mail, or a folder of .eml files. The window lists the steps to get one. Sotto takes only what you typed yourself, shows the people, words and habits it found with a reason for each, and adds what you tick. Lines with passwords, numbers, addresses, health or money are skipped, but look through the list: a private word may look like any other. The mail is never copied, saved or changed, and you can delete the file afterwards. Where the first words may be about somebody else ("Hi Tom, Sarah, Mike and I"), or you write both ways, a dictated mail stays as it is. Dictated mails then get your kind of greeting, sign-off, paragraphs and lists; no words are added. Remove All in the same window takes it all out again, except entries you changed since, and offers Undo until you close the window. Backups made before still hold it, encrypted, until they rotate out.

### Knows what you are working on

Each of these has a switch, and with a switch off Sotto does what 0.3 did.

- **Your project.** In a terminal, an editor or an AI app, "index dot t s" comes out as `index.ts`, and "open the dictation controller" or "the dictation controller class" as `DictationController`, when the project you are in has a file or type of that name. Everyday words stay words ("the last word", "the search index") unless the sentence points at the name like that, or you wrote the name in place of the words once. The project is the one the window title names, or the last one touched. The menu bar shows it as "Working on" and lets you fix one or turn it off. Names are read with git from the folders in Settings, Directory, and stay in memory.
- **Words that earn their place.** Words you say often are listened for first. Change a word back to what you said twice, and Sotto stops listening for it. The Directory shows Listening, Waiting or Stopped for each word.
- **New words once a day.** While the Mac is idle and on power, Sotto looks for names you keep saying and lists them in the Directory, each with where it was found, Add and Never. A name of your present project that you said three times is added at once; it says so and can be taken out. It reads its own history, and Wispr Flow and Claude Code only after you used Find My Words once or switched it on in Settings.
- **A style for each app.** Settings, Cleanup, Cleanup by app has a choice for chats, mail, notes, coding tools and the rest; the menu bar changes only the app you are in ("In Slack: Tidy, no final period"). Choose the same cleanup three times in one app and Sotto offers to keep it there.
- **Snippets.** Say "my work address" and a stored text is pasted, exactly as you wrote it. In the middle of a sentence say "insert my work address". `{date}` and `{clipboard}` are filled in; what was on the clipboard is not kept in History.
- **Teach a word from anywhere.** Select the wrong word and press Control-Option-T, type the right one, press Return. The last dictation is put right too.
- **About me** (off). Two short texts, how you write and what you work on, that cleanup is shown when they matter.

## Meetings

Open Meetings and click New Meeting when a call begins (or use New Meeting in the menu bar). Sotto records two things until you click Stop Meeting: your microphone, and what the Mac is playing, which is everyone else on the call. It works with any app (Discord, Zoom, Meet in a browser), with no bot joining the call. The menu bar icon shows the recording symbol the whole time.

- **Live transcript, with names.** Each sentence appears a moment after it is said. A name follows once Sotto is sure of the voice, usually within ten seconds; until then it says Speaker 2, or nothing yet. Click a speaker to say who it is, and the name goes to everything that voice said and will say. A dictation during the meeting goes first, and the recording never waits for names. When the meeting ends Sotto goes over everything once more and may correct a name, but never one you typed. Settings, Meetings can turn live names off.
- **Who said what.** Sotto tells people apart by voice, not by where the sound came from: two people in your room are two people, and a change of speaker in the middle of a sentence is cut there. "Me" is whoever matches your own voice, which Sotto learns from your dictations (numbers only, encrypted; Settings, Meetings turns it off; Forget there does both). Settings also lets you read a short text aloud, so it knows your voice right away. Until it does, a single voice at your microphone counts as you, and when there are several, Sotto asks once which one is yours.
- **Names.** New Meeting asks who is joining (optional). Names are a hint, not a limit. A voice Sotto is sure of is named and marked "Recognized by voice"; when it is only guessing, from the voice or from someone saying a name, it asks "Is this Dana?" and changes nothing until you answer. Naming a voice remembers it for the next meeting, and offers to name the same voice in earlier ones.
- **Fixing it.** Click a name in the transcript to change who said that part, one line of it, or everything by that voice. When somebody says too little to judge the voice by, those lines are shown as "Someone, maybe Dana" after the voice they sound most like: click to confirm or change it. Until then they are a guess: marked in search and answers, listed as "Maybe" on Dana's page, and never one of Dana's tasks. The Speakers card names, merges and undoes; a correction also corrects what Sotto learned. The Directory shows whose voice is known, and Forget Voice removes it, also from past meetings (older backups keep it until they are replaced by newer ones, and the copy from before 0.3.0 until you delete it). While a recording is kept (Settings, Meetings, Meeting recordings), its speakers can be identified again (Identify Again). Single lines you said are yours stay yours; a voice you confirmed as yours can lose a line that turns out to be somebody else's. A name you gave stays with its voice; when that voice is no longer clear, the name comes back as a question.
- **Calls on speakers.** What the Mac plays is removed from your microphone (Apple's echo removal), so the others' words are not labelled as yours. Turn it off in Settings, Meetings if your side sounds cut off.

![Notes of a made-up meeting: each line has the time where it was said](docs/pictures/notes.png)

- **Notes.** When the meeting ends, the cleanup model writes a summary, decisions, what is to do and open questions from the transcript. Sotto does not shorten what the model wrote (later lines are under "Show more"), says which minutes are missing when a part could not be read, and lists a task that nobody was heard to take on under "Maybe", but the model is asked for the ones that matter most, so a long meeting can have more than its notes say. Change, add or remove lines, and tick tasks off: that stays when the notes are written again, and "by Friday" at the end of a task gets its date. These notes come from a small model: check anything that matters against the transcript. For notes you want to forward, choose Gemma 4 26B under Settings, Meetings, Notes model (15 GB, loaded only while it writes). When it is on this Mac already, the notes of a meeting offer it in one line, and offer to write the last two weeks again. During a call, or when memory is short, the small model writes a draft, and better notes follow by themselves, often once nobody has used the Mac for ten minutes or its screen is locked: then the large model may ask for more memory, and gives it back as soon as somebody is there again. The line under Notes says who wrote them. With the large model every line is checked against what was said, a click opens the place, what nearly holds waits under "Maybe", and the notes know the kind of meeting (General, One-on-one, Standup, Call with a client, Class or talk). They have fewer lines and still are not proof: look at the quote before you act on it.
- **During the meeting.** Type into My notes beside the transcript: your words stay as you typed them, and the notes are built around them. Catch Me Up says what the last ten minutes were about. What you dictate into another app meanwhile is left out of the meeting, with a line that brings it back.
- **Offer to record.** When a call app (Zoom, Teams, Discord, Slack, FaceTime, Webex, Signal, Telegram and others) starts using the microphone, or a browser uses it and plays sound at the same time, a small panel asks whether to record it (Record, Not Now, Never for Zoom or whichever app it is). A call that begins while you dictate or while another meeting is recorded is offered right after, or as a new meeting that ends the present one in one click. A question nobody answers shrinks to one line and stays until it is answered or the call is over. Sotto never starts a recording on its own. With Use my calendar on (Settings, Meetings), the panel and New Meeting, also the one in the menu bar, are filled in with the event's title and attendees, and a meeting with a call link is offered a minute before it starts. The calendar is read on this Mac only.
- **The end of a call.** However the recording began, Sotto asks when the call is over. If nobody answers, no call app has the microphone or plays sound, and nobody has spoken for three minutes, the recording ends by itself and says so; Go On records again, as a new meeting. A muted call goes on. A meeting in a room is only asked about after ten minutes without a word, and ends after twenty. Quit asks first while a meeting is recorded.
- **Sharing.** Copy for AI puts the notes and the full named transcript on the clipboard as Markdown, ready to paste into an assistant; Save as Markdown writes the same to a file. Tasks nobody was clearly heard to take on stand apart there, under Maybe. In Settings, Meetings you can choose a folder (a notes vault, for example) that every finished meeting is saved to on its own. That copy is a plain, unencrypted file. Each meeting has one: when a name or the title changes, Sotto replaces the file it wrote, unless you edited it, and then it leaves yours alone and writes a new one. A file from 0.2.0 that Sotto does not recognize as its own stays next to it. Deleting a meeting, or everything, does not delete these copies. From the terminal: `Sotto --meetings --markdown [id]`.
- **Permission.** The first meeting makes macOS ask to let Sotto record system audio. If you decline, the call side stays silent: allow Sotto under System Settings, Privacy & Security, Screen & System Audio Recording (the "System Audio Recording Only" list). Sotto never records the screen.
- **Use headphones when you can.** On speakers the microphone hears the call too. Sotto recognizes the other side's voices on your microphone and hides those lines, but headphones give a cleaner transcript.

Meetings follow the same rules as dictation: a row exists before any audio is captured, both sides are flushed to encrypted journals every second, each sentence is saved as soon as it is transcribed, and a meeting cut short by a crash is finished from its journals on the next launch, once the speech model is loaded. Speech that could not be transcribed is never skipped silently: the meeting says so, keeps its recording and has a Try Again button. A microphone that drops out, for example while a headset is switched, is started again until it works, and the meeting shows while it is gone. Meeting audio follows the audio retention setting unless Meeting recordings says otherwise.

### Captions

![The captions window: the words of a call as they are said](docs/pictures/captions.png)

A small window over the call shows the words of both sides as they are said. It opens with a meeting, stays above other windows and a full-screen call, and never takes the keyboard. Words that may still change are dimmer.

- **Look back**: scroll up and it stays there while new words keep coming. Back to now goes back.
- **What did I miss?** (Control-Option-M) shows the last 30 seconds, large and still. Once more: 30 seconds further back.
- **Click a line** to mark it. The mark stands at that line on the meeting's page.
- **Control-Option-C** shows and hides the window. With the pointer on it, Command-plus and Command-minus change the text size.
- **Without a meeting**, for a video or a talk: Start Captions in the menu bar, or the same shortcut. They stay on until you stop them: while the screen is locked, the displays are off or the Mac sleeps they rest, and afterwards, or after a meeting, they go on in the same window by themselves. Settings, Captions, Start captions with Sotto opens them at every launch. Nothing is saved until you choose Keep This Text, which makes a quick note. Closing asks before it deletes words, and no sound is written to disk. A long day has more words than the window lays out at once: scrolled up, Earlier words brings the ones before, and Find looks in all of them.
- **When the sound stops**, for example while a headset changes, Sotto tries again until it is back. After three seconds one line in the window, in Meetings and on Home says since when.
- **Sharing your screen**: Sotto asks macOS to leave the captions out, but Zoom, Teams and other new apps can still show them. Share one window instead of the whole screen.

The saved transcript is made without the captions. When the Mac is hot or busy, captions come later first, and say so. Look, size and switches are in Settings, Captions.

## Home and what is yours to do

Home has five things. The first line says that dictation works ("Ready. Hold Left ⌃⌥ and talk."), or names what is missing; Captions and New Meeting stand beside it whatever it says. With Use my calendar on, a small line under it names the next meeting of today; a click opens New Meeting filled in with it. Below is the last thing you said, with Copy and Fix, or the meeting being recorded with its two newest lines. Then **Your dictation**: four numbers since your first dictation (words dictated, dictations, time speaking, and time saved against typing at 40 words a minute), and **Last 14 days**, a bar per day; point at a bar for the day and its words. Then comes **Yours to do**.

- **What is in the list.** Only what is certain: a task you typed, a task you changed or kept in the notes, and a task the notes list under your name that the transcript backs (you promised it, or it was given to you by name and you did not refuse). It is shown in the notes' own words. Nothing is reworded.
- **By when.** A day stands at the right only when one was said: "5 days late", "Today", "Thursday", "Jan 4". Home shows seven rows: what is due today first, then what is late by up to a week, then the days to come, then what has no day. The link beside the heading ("All 12") opens the whole list on your page.
- **Add a task.** Type into the last row and press Return, or hold the dictation keys in it and say it. "On Friday" or "1/14" gives it a day.
- **Ways out.** Tick the box when it is done; it stays for ten seconds, so that you can take the tick back, and is then under Done on your page. Point at a row, or right-click it, for the others: Not a Task, Not Mine (it goes to the page of whoever it belongs to, when that is known) and Later (hidden until tomorrow or next week, and listed under Later on your page). Each can be undone for ten seconds, where the link stands.
- **Maybe.** A sentence that only sounds like a promise is never in the list or in a count. It waits under Maybe on your page, where Add puts it into the list and No removes it. Home says "3 maybe" beside the heading when there are some, and when nothing is certain: "Nothing certain to do. 3 are under Maybe."
- **Older.** What has no day and is more than 30 days old, or is more than 30 days late, is folded under Older on your page, with Clear Older. What you typed or added from Maybe never goes there. On the first start of this version, what was only a maybe and is more than two weeks old starts there too; newer ones start under Maybe. A task from your notes for a day that is not long past stays in the list. Home says "9 older" beside the heading, and when there is nothing else: "Nothing new to do. 9 are under Older."

Your page is the link beside the heading, or Your Page in the Directory's toolbar. The rules are in `docs/todo.md`.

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

Everyone in your meetings has a page: the arrow beside a person in the Directory, a name in a transcript (Open Dana's Page), a name in a search result or an answer, or Command-I. Your own is Your Page in the Directory's toolbar.

- **Said** is what they said, newest first, with a search of its own. **Meetings** tells being heard from being listed, or only invited in the calendar. **About** is what others said about them by name. Everything opens at its line; Command-[ goes back.
- **To do** is what the notes list under their name, and what you gave them with Not Mine. Tick one off with its box or Command-D. What they only said they would do is folded under Maybe. The tick is saved with the meeting, encrypted, and stays when the notes are written again; an item whose wording changed a lot, or that has another number, shows as open again.
- A voice Sotto is only guessing is marked Maybe, and an answer that rests on one is marked uncertain.
- Two people with the same first name each have a page. Lines that only say the first name are left out, and the page says so. Someone you rename in the Directory keeps the meetings that still say the old name.

## What's new, Tests and Quality

**What's new** (under Settings, About, in the Go menu, and once after an update) begins with what 4.2 changed, as a short list: what it is and how to try it, with nothing to decide. Under it stands everything that came with 4.1 and 4.0: what it does in one line, a switch, and Keep or Drop, and for the ones that matter most a way to try it and what it measured, with how. "Turn Everything Off" is 3.0 again in one click. "Copy My Choices" puts your choices on the clipboard as plain text, and `Sotto --verdicts` prints them.

**Tests** settle small questions by numbers. A test has two ways of doing one thing, switches between them (by dictation, or by day for what you see or hear) and counts how often the text was pasted and left unchanged. What Sotto could not check (a terminal, a message that was sent) is counted apart. A test never changes a setting: change the one it is about, or turn everything off, and it ends. How it decides is in [docs/tests.md](docs/tests.md). None starts by itself. Three wait for a click: the start sound against silence, words while you talk, and the cleanup prompt. "Which is better?" shows the same dictation cleaned up two ways without a label: press 1, 2 or 0. `Sotto --trials` prints how they stand.

**Quality** shows your words per day over the last 14 days and how dictations went: left unchanged, edited, dictated again or not pasted, how many Sotto could not check, words you fixed per 100 by week and app, the speed from key up to text, how often cleanup was skipped and why, and the words you fix most, with Teach.

All of it is counts and times kept next to each dictation, on this Mac, deleted with the dictation. The sums of an ended test stay until you clear it, and Delete All Data removes everything. It never leaves the Mac, and Tests can be switched off on the What's new page.

`Sotto --replay` runs the dictations you corrected (and recordings you chose to keep under Settings, Privacy) through the present settings and prints totals only: how many words differ from what you wanted, before and now.

## Where your data lives

`~/Library/Application Support/Sotto/`

- `sotto.sqlite`: history and Directory, snippets, About me and what was learned about your words. Transcript text and every Directory word are AES-256-GCM encrypted before they are written; the file contains no readable speech.
- `meetings/`: encrypted meeting audio, two files per meeting (microphone and call), deleted by the same retention setting. Titles, names, notes and transcripts are in `sotto.sqlite`, encrypted like everything else.
- `audio/`: encrypted recordings, flushed to disk every second while you speak. By default a recording is deleted as soon as its text is saved. Cancelled or failed recordings are kept for 7 days after the last try so they can be transcribed from History.
- `backups/`: encrypted backups (default location, changeable in Settings). The newest 30 stay, then the last one of each day for two weeks and of each week for two months, and one from before the first start of each new version (the last six). So what you delete can still be in a backup for about ten weeks, and in those from before a version for longer. On the disk your history is on, a backup shares its contents with the history and takes little room; on another disk each one is a full copy. A backup that no key could restore never replaces one that can be restored. They hold text, not recordings of meetings. After a restore, recordings of meetings it does not know are kept for 7 days, or as long as Meeting recordings says. What a restore replaced is kept as `pre-restore-` for at least 30 days.

The encryption key is a generic password in your login Keychain ("Sotto encryption key"). Settings, Privacy, Recovery key shows it so you can save it in a password manager. Without that key, backups cannot be read on another Mac.

The encryption protects the files, the backups and other accounts on the Mac. It does not protect against software that runs as you: that can also start `Sotto --meetings` and read your meetings in plain text, which is what the command is for.

### Taking your words along

Settings, Privacy has **Move my words to another Mac** and **Bring in words from another Mac**. The file holds your Directory with its misheard spellings, your snippets, styles per app, switches and shortcuts. It has no dictation, meeting, note, voice or anything from your mail, and the remarks you wrote about people and About me stay behind too. Names of people in your Directory do go along: look through it when the other Mac is not yours alone.

The file is locked with a passphrase of at least 10 characters (AES-256-GCM, the key made from it with 600,000 rounds of PBKDF2). Without it nobody can open the file. Bringing in only adds: a word, snippet, style, switch or shortcut that is on that Mac already stays as it is. Sotto says what it added, and Take Back in the same place removes it again, except what you changed since.

To take everything along, history included, use a backup and the recovery key instead.

### Two versions at once

Only one Sotto works on your history. When another one is open, the new one asks before it does anything: it can quit the other one in the normal way, wait until that has written everything, and go on, or quit itself. When an older Sotto is opened while 0.4.0 runs, 0.4.0 lets go of the keys and the microphone, saves what you were saying and asks which of the two should stay. A meeting that is being recorded goes on: then the older one is asked to quit right away.

When the screen is locked, the Mac goes to sleep or somebody else logs in, a dictation ends. What you said is in History and is not pasted. A meeting goes on.

### Going back to 4.0

4.0 (0.4.0) opens the same history as 4.1 (0.4.1). It does not show tasks you typed, lists again what you put off or said is not yours, and drops the marks from captions in a meeting whose notes it changes. All but those marks are back when you open 4.1 again.

From 4.2 back to 4.1 or 4.0: they delete all but the newest 30 backups that are called `sotto-`. The one of each day and week is called `day-`, and the one from before a new version `version-`, so those stay. An older version does not list them (give a copy a name that begins with `sotto-`), and its Delete All Data leaves them in the folder.

### Going back to 0.3.0

Before 0.4.0 adds anything to your history, Sotto writes one copy of it, `before-4-<date>.sqlite`, in the backup folder, and opens it again to check it. It never rotates out: Settings, Privacy shows it and can delete it. On a full disk the history is left as it is and Home says so, until the copy could be written. A history that 0.4.0 had already used without such a copy does not get one: it would not be from before. Finish a meeting that is still being worked on in 0.4.0 before you go back: 0.3.0 cuts recordings differently, could miss speech in it without saying so, and then deletes the recording.

0.3.0 opens the same history. It does not show what only 0.4.0 knows, and mostly leaves it alone. What it changes counts when you come back: a dictation it transcribed again, or meeting notes it wrote, which then get what you typed or changed by hand added to them.

The copy is only needed when something looks wrong there. 0.3.0 lists it under Settings, Backups once a copy of it has a name it knows and a new date:

```bash
cp before-4-<date>.sqlite sotto-before-4.sqlite && touch sotto-before-4.sqlite
```

### Going back to 0.2.0

Opening 0.2.0 again on the same history deletes the recordings of finished meetings that Meeting recordings kept, because it does not know that setting and follows the one for dictations. The transcripts stay. Meetings and people it saves again lose what only 0.3.0 knows, such as learned voices and ticked action items.

So before the first launch of 0.3.0 changes anything, Sotto writes one snapshot of your history, `before-3-<date>.sqlite`, in the backup folder. It is never replaced by a newer one: Settings, Privacy shows it and can delete it. To go back:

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
- You can start the next dictation while the last one is still being worked on. Texts arrive in the order you spoke them, and never while the shortcut is held.
- For each dictation Sotto keeps a few numbers, encrypted next to it on this Mac: how long each step took and whether cleanup was used. No words, nothing leaves the Mac, and they are deleted with the dictation.
- Cleanup output is checked word by word before use. A changed number, name or "not", a statement turned into a question, a word nobody said or a lost passage is usually noticed and put back the way you said it, and the rest of the cleanup stays. If the model answers instead of editing, Sotto delivers the original.
- Long dictations are cleaned in pieces, the finished ones while you still talk. A short sentence that needs no fixing is pasted without asking the model.
- "Scratch that", said as a sentence of its own, removes the sentence before it on the same line. The original stays in History. It does nothing while cleanup is off.
- When you correct a dictation in History, Sotto keeps what it said before, encrypted next to it, and does similar ones the corrected way. It is deleted with the dictation.
- Each of these has a switch. With all of them off, cleanup works as in 0.3.0.

## Making a download for other Macs

`scripts/release.sh` first looks for everything that would stop it at the end: release notes, a clean tree, the exact package versions, and that nothing private is in the repo (`scripts/check_public.sh`). Then it builds a Release copy, signs it with a Developer ID certificate, runs the self test, has Apple notarize the app and the DMG, and staples both. When Apple refuses, its own reasons are shown. The DMG in `dist/` opens on any Apple Silicon Mac with macOS 14.2 or later: no Xcode, no developer account. The one-time setup (certificate and notarization credentials, both kept in the Keychain) is described at the top of the script.

```bash
scripts/release.sh --check      # only the look before the long part
scripts/release.sh              # signed and notarized
scripts/release.sh --unsigned   # test the script without a certificate
scripts/release.sh --publish    # also attach the DMG to a GitHub release
```

`scripts/check_public.sh` looks for home folder paths, mail addresses, keys, private words and references to files that are not here, also in the words of the pictures. It prints places, never what it found. Your own list of private words belongs into `~/.config/sotto/private-words.txt`. `--history` also looks through every commit since `origin/main`.

The build goes to `build/release`, so the Debug app you run from `build/` is left alone.

## Self test

Runs the storage, encryption, journal, backup and guardrail checks on a throwaway folder and key. It never reads the real history or Keychain.

```bash
build/Build/Products/Debug/Sotto.app/Contents/MacOS/Sotto --selftest
```

Add `--audio <file>` to transcribe a recording and simulate crash recovery, and `--polish` to load the cleanup model and run sample edits (including Directory hints). Developer extras:

- `--audio <file> --vocab "Kedi,Grafana"` transcribes the file with and without listening for those words.
- `--polish --polish-text "first text|second text"` cleans the given texts and prints the results.
- `--mine` prints what Find My Words would suggest from this Mac's Wispr Flow, Claude Code and project folders (not Sotto's history: the self test never opens the real Keychain).
- `--snapshot <folder>` renders the Meetings, Directory, Settings and Home tabs and the Learn review list to PNG files.
- `--only safety` runs only the checks on recordings, backups and exported files.
- `--search-snapshot <folder>` renders only the search screens. `--search-bench [300,10000]` compares the search with the one it replaced and with SQLite's full text search on made-up data (add 100000 for the largest size, which takes about a minute).
- `--practice-snapshot <folder>` renders the tabs, search and a person's page on made-up data in a small and a large window (light) and a usual one (dark), and the empty and live screens. `scripts/practice.sh` opens a copy of the app on the same data to click through, next to your own Sotto and without touching it.
- `--person-snapshot <folder>` renders the pages of people in light and dark.
- `--ask-bench tuning|final [--ask-noise <folder>]` asks made-up questions with known answers and marks the results (needs the cleanup model); `--ask-live` checks that a dictation interrupts an answer; `--ask-snapshot <folder>` renders the answer screens in light and dark.
- `Sotto --meetings` (not a self test: it reads the real history) lists recorded meetings; `--notes` or `--transcript` prints the newest one, and `--draft-notes --with "Ana"` writes its notes again and prints them without saving. `--compare-voices` shows who said what by the method up to 0.2 and by voice, side by side, for a meeting whose recording is kept.
- `--meeting <call audio> [--meeting-mic <file>] [--people "Ana, Ben"]` runs audio files through the meeting pipeline as an interrupted meeting: journals, recovery, transcript, voices and, with `--polish`, notes. It does not exercise live capture of system audio; that needs a real call.
- `--bench dictation` measures how well dictations are heard, on public and made-up clips: see [docs/dictation-evaluation.md](docs/dictation-evaluation.md). `--bench early`, `--bench tail` and `--bench cutting` look at listening ahead, the end of a recording, and the stretches of a meeting.
- `--voice-eval` compares ways of telling people apart on public recordings: see [docs/voice-evaluation.md](docs/voice-evaluation.md).

## Not in this version

- Languages outside Parakeet v3's 25 European languages (no Chinese, Japanese, Korean, Arabic or Hindi).
- A "do not save this dictation" mode.
- Meetings: no audio playback. When two people talk at the same moment, the speech model writes down one of them.

## License

MIT, see `LICENSE`. The speech and language models are downloaded from Hugging Face under their own licenses, listed on each model's page.
