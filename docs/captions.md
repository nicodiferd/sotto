# Captions

The words of a call as they are said, in a small window over it. Files: `Core/Captions.swift` (sound, what is settled, lines, pace, echo), `Services/CaptionHearer.swift` (the passes), `Services/CaptionsController.swift` (a meeting, on their own, looking back, marks), `UI/Captions`.

## Where the sound comes from

`SoundKeeper` keeps one sound coming, for a meeting and for captions alike: the microphone (`CallMicrophone`) or what the Mac plays (`SystemAudioTap`). It looks twice a second.

| What it sees | What it does |
| --- | --- |
| It does not open | Tries again once a second, after ten tries slower, up to every 10 s, until it works |
| Another output device, another rate or format, Core Audio began again | Opens it again at once |
| A microphone delivers nothing for 1.5 s (5 s at the start) | Opens it again, the next microphone when it was the microphone's fault |
| An app plays to a device, and the tap delivers nothing for 2 s | Opens it the other way: on the tap alone, or on the clock of the output device |
| An app plays, and only exact silence comes | A muted call looks the same. It is opened again after 20 s, 40 s and so on, and nothing is said |
| No app plays | Nothing: there is nothing to hear |

Trouble that lasts 3 seconds is one line in the captions window, on the meeting's page and on Home: since when, and that Sotto is trying again. It goes away with the sound. Only silence is said in two cases: after the sound had to be opened again and an app plays for half a minute ("No sound from the call since 10:42"), and when no sound ever came although an app plays (macOS may not let Sotto listen, or the owner waits alone in a call: once sound was heard since Sotto was opened, the permission is not mentioned, and the small panel waits a minute). In a meeting both need a call: an app that uses a microphone, or a call that was heard before. Captions on their own do not ask to allow sound once any was heard since Sotto was opened.

`RightSpeed` holds back a tenth of a second at a time and counts its frames against the clock of the device. When the rate a tap names is not the real one, the real one counts.

## Who has it

There is one tap. When a meeting begins, captions that run hand theirs to the recording, and get it back when the meeting ends (`SoundKeeper.give`, `MeetingCapture.handOver`). The change happens between two pieces of sound, so no sample is lost and none comes twice. In a meeting the captions get a copy from the recording, as before.

Captions keep one clock and one list of words through all of it. `CaptionTrack.offset` is where the clock of the meeting begins on the clock of the captions; names and marks are looked up through it.

Captions the owner started (`isWanted`) stay on until the owner stops them. They rest while the screen is locked, all displays or the Mac sleep, another user is at it or another Sotto has taken over, and during a meeting when captions for meetings are switched off. Words from outside of meetings are nowhere else: closing and quitting ask about them (`hasUnkept`), a meeting does not make a note of them.

## How it works

1. The recording hands a copy of its samples to `CaptionSound`, one per side, which keeps 30 seconds in memory and knows when somebody talks.
2. While somebody talks, a pass every 0.6 seconds hears the stretch that is not settled yet, with 4 seconds before it, with the speech model that is loaded anyway. A side where nobody talks costs nothing.
3. `CaptionEar` settles a word when two passes agree up to it and it ended 0.9 seconds ago. An open word shows when the model is at least 90% sure of it or two passes heard it. After 11 seconds without a pause words settle anyway, so a pass never hears more than the model takes at once (15 seconds).
4. `CaptionEcho` leaves out the call where it comes back through the microphone.
5. Names come from the live names (`LiveSession.voices`), a few seconds after the words. A line two people share is cut then.
6. A dictation is left out like in the transcript. While its text is heard, captions wait.
7. `CaptionPace` makes passes rarer on a Mac that is hot, saving power or busy, and the window says so.

## On a shared screen

The window has `sharingType = .none`. Older ways of capturing the screen leave such a window out. ScreenCaptureKit, which current call apps use, is reported to ignore it since macOS 15.4, and Apple's answer is that there is no public way to prevent capture: [Apple Developer Forums 792152](https://developer.apple.com/forums/thread/792152), [Tauri 14200](https://github.com/tauri-apps/tauri/issues/14200), [Electron 48258](https://github.com/electron/electron/issues/48258). Nothing was found about macOS 27, and it was not tried in a real call. So Settings says what helps: share one window.

## Measured

`Sotto --selftest --bench captions`: AMI meetings (CC BY 4.0) from `~/Library/Caches/sotto-eval`, the owner's headset as the microphone and the others as the call. The sound arrives on a simulated clock, 85 ms late as from a microphone, and the time each pass really takes is added. "Delay" is from the end of a word in the saved transcript to that word on the screen.

| Test split, 8 meetings, 3 minutes of each, Release | |
| --- | --- |
| From a word to the screen | median 0.71 s, 9 of 10 within 1.53 s |
| Words that changed after they showed | 2.8% |
| Settled words that changed | 0 |
| Different from the saved transcript | 8.6% of 2,544 words |
| Wrong against what people really said | 18.1%, the saved transcript 18.1% (2,779 words) |
| A whole meeting of 49 minutes, much of it two at once | 0.85 s and 1.84 s, 3.0% changed, 7.9% different; memory 421 to 430 MB |
| Work | about 190 s of passes an hour (306 s in the busiest meeting), 43 ms a pass |
| Processor with a real clock, 3 minutes | 6.2% of one core, 1.2% without captions |
| A dictation of 10 s next to it | median 46 ms, slowest 65 ms; without captions 54 ms, slowest 122 ms (36 each, no difference) |
| The saved transcript, heard while captions ask for the model all the time | 0 of 135 stretches differ; 66 ms a stretch instead of 54 ms (Debug) |
| The call on speakers, no echo removal (4 meetings) | captions 22.2% wrong, the transcript before its echo lines are hidden 76.4% |

Tried and left (`--ways`):

- Nemotron Streaming 0.6B, 560 ms: 0.54 s and 0.90 s, 4.8% changed, 17.9% wrong against 15.5% for the transcript on the same 4 meetings, 11.1% different from it. Quicker by 0.2 s, but a download of 620 MB, one model per side in memory, English only, and no Directory words.
- Parakeet EOU 120M, 320 ms: 21.8% wrong where the passes had 14.7% (2 validation meetings).
- Showing every open word at once: 0.44 s, but a third of the words changed under the reader's eyes.

Not measured: a real call, a headset that is switched during one, the names on real voices next to the captions, and an hour on a real clock.
