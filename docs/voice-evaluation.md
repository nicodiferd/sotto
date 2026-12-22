# Comparing ways of telling people apart

Sotto decides who said each word in a meeting by voice. This page says how that was measured against the method up to 0.2, and how to measure it again.

## Repeat it

Needs about 25 GB of disk, [uv](https://docs.astral.sh/uv/) and `ffmpeg` with Opus. Everything lands in `~/Library/Caches/sotto-eval`; nothing goes into the repository or the app.

```bash
# 1. Download AMI and build the situations (about 20 minutes, once)
uv run --with pyarrow --with soundfile --with numpy --with scipy scripts/voice_eval_prepare.py

# 2. Hear every recording once: words, voices, cadence (about 1.5 minutes per recorded half hour, kept between runs)
S=build/Build/Products/Debug/Sotto.app/Contents/MacOS/Sotto
nice $S --selftest --voice-eval listen --split validation

# 3. Compare (a few minutes)
nice $S --selftest --voice-eval score --split validation
```

`score` takes `--situation "room, table mic"`, `--variants today,prints`, `--only ES2011a,ES2011b`, `--detail` (every meeting) and `--no-owner` (as if Sotto did not know your voice yet). `--split test` is for a final number only. Tune on `validation`.

`--selftest` keeps it on a throwaway folder and key: it never opens your history.

To compare the two methods on one of your own meetings, keep its recording (Settings, Meetings, Meeting recordings) and run `Sotto --meetings --compare-voices [id]`. It prints both side by side and saves nothing.

`scripts/voice_eval_calibrate.py` prints where the limits in the code come from.

The numbers below were measured with FluidAudio 0.18.5, which `project.yml` pins. Another version can hear voices differently: measure again before changing it.

## Results

The 16 AMI test meetings, run once on 2026-12-22 after everything was tuned on the development meetings. 33 chances each to recognize someone met before and to leave a stranger unnamed. Lowest and highest meeting in brackets.

**Words on the wrong person**

| Situation | Up to 0.2 | By voice | By voice, the 12 meetings where your voice is known |
|---|---|---|---|
| Call, headset | 9.6% (2.9 to 19.0) | 2.1% (0.4 to 4.3) | 2.4% (0.4 to 4.3) |
| Call on speakers | 11.7% (6.1 to 22.4) | 2.4% (0.6 to 4.6) | 2.6% (0.9 to 4.6) |
| Room, table mic | 54.6% (10.6 to 68.6) | 17.5% (1.5 to 62.0) | 4.1% (1.5 to 7.7) |
| Room, near mics | 54.5% (4.6 to 66.8) | 16.6% (0.8 to 61.6) | 3.6% (0.8 to 6.4) |
| Mixed | 20.1% (4.3 to 35.7) | 5.8% (0.6 to 29.0) | 2.1% (0.6 to 4.2) |

In four meetings there was not enough solo speech of the owner in another session to learn their voice (20 seconds over three clips), so Sotto fell back to "the microphone is me", which is wrong in a room. That is what a new user gets until a few dictations are in. The last column was split out after the run.

**Names**, right / wrong / unnamed for people met before, and strangers wrongly named

| Situation | Up to 0.2 | Voice prints | Cadence only | Prints and cadence |
|---|---|---|---|---|
| Call, headset | 23 / 0 / 10, 0 | 33 / 0 / 0, 0 | 23 / 4 / 6, 7 | 33 / 0 / 0, 0 |
| Call on speakers | 23 / 0 / 10, 0 | 33 / 0 / 0, 0 | 25 / 1 / 7, 7 | 33 / 0 / 0, 0 |
| Room, table mic | 0 / 33 / 0, 33 | 24 / 9 / 0, 9 | 21 / 9 / 3, 13 | 24 / 9 / 0, 9 |
| Room, near mics | 0 / 33 / 0, 33 | 24 / 9 / 0, 9 | 21 / 9 / 3, 11 | 24 / 9 / 0, 9 |
| Mixed | 16 / 11 / 6, 11 | 30 / 3 / 0, 3 | 25 / 3 / 5, 9 | 30 / 3 / 0, 3 |
| Met on a call, then in a room | 0 / 33 / 0, 33 | 24 / 9 / 0, 9 | 17 / 9 / 7, 17 | 24 / 9 / 0, 9 |

Every wrong name under "voice prints" is "Me", from those same four meetings. No voice was given another person's name.

**The rest**, up to 0.2 and by voice: people counted wrong in 16 and 3 of 16 meetings (call), 16 and 1 (on speakers), 16 and 5 (table), 16 and 4 (near), 2 and 8 (mixed, mostly one voice too many). Words said at the microphone but hidden as an echo: 6.0% and 4.8% on speakers. Working out the voices of a 50 minute call took 86 s with the new method and 29 s with the old one, both sources, debug build, Apple M5 Pro in normal use.

**Cadence** does not take part in the decision. On the development meetings, voice prints told 21 people apart without a single error over 55,000 pairs from different meetings, and cadence was wrong for 14% of pairs, nearly all of its value coming from pitch. Speaking rate, pauses and rhythm vary about as much within one person as between people. Adding it to the prints changed no name on either set, and on its own it named strangers.

### Second run, with a better start

The same 16 test meetings a second time, on 2026-12-22, after three changes tuned on the development meetings: voices at the microphone stay apart before the owner's voice is known, the owner is asked once which one is theirs, and scraps of a voice heard better elsewhere no longer count as a person. The meetings had been seen once by then, so read these next to the first run, not instead of it.

Words on the wrong person:

| Situation | Before, voice known where possible | Now | Before, voice never known | Now |
|---|---|---|---|---|
| Call, headset | 2.1% | 2.1% | 2.1% | 2.1% |
| Call on speakers | 2.4% | 2.3% | 2.3% | 2.3% |
| Room, table mic | 17.5% | 3.7% | 54.6% | 3.7% |
| Room, near mics | 16.6% | 3.2% | 54.5% | 3.2% |
| Mixed | 5.8% | 1.9% | 17.2% | 1.8% |
| Met on a call, then in a room | 13.8% | 3.0% | 42.5% | 3.0% |

(Development meetings, voice never known: 61.4% to 5.5%, 61.2% to 4.1%, 22.0% to 2.8% and 46.9% to 4.8% for the last four.) No wrong names in any of them, and no stranger named. The question comes up once per owner. Once it is answered, 3 to 8% of the words shown as "Me" are someone else's in a room (table microphone) or mixed meeting.

Meetings with the wrong number of people in the mixed situation: 5 of 18 to 1 of 18 (development), 8 of 16 to 3 of 16 (test). The price: in a long meeting, someone with less than 5 seconds of clear speech is folded into the voice they sound most like, up from 3. AMI has nobody who says that little, so this harm would not show here.

### The mark for a few words

A voice with too little clear speech to judge (under 5 seconds in a long meeting, or up to 15 when it does not sound like one person) goes to the voice it sounds most like. Those lines are shown as "Someone, maybe Dana". Counted on the 18 development meetings, the owner's voice known where possible, FluidAudio 0.18.5. A line counts as wrong when more than half of its words belong to somebody else than whoever says most under that name:

| Situation | Lines marked | of them wrong | Words wrong without a mark |
|---|---|---|---|
| Call, headset | 197 of 8,990 (2.2%) | 45% | 2.3% |
| Call on speakers | 84 of 8,783 (1.0%) | 55% | 2.6% |
| Mixed | 443 of 9,335 (4.7%) | 62% | 2.2% |
| Room, table or near mics | 0 | | 4.7%, 3.8% |
| Met on a call, then in a room | 54 of 7,777 (0.7%) | 37% | 4.2% |

So a mark is right about half the time, and most wrong words still carry none: they are mistakes about longer voices. The lines are counted after cutting, so a mark is often a word or two. The test meetings were not used.

## Live names

`--voice-eval live` plays the development meetings against a clock: the recording is written a second at a time, lines arrive when they would be transcribed, and the time the live work takes counts. Release build, Apple M5 Pro, 18 meetings, the owner known from dictations and every second person met before.

| | Call, headset | On speakers | Room, table mic | Mixed |
|---|---|---|---|---|
| Words on the wrong person, live | 3.1% | 3.2% | 5.3% | 3.5% |
| after the call | 2.6% | 2.9% | 5.1% | 3.2% |
| Names of people Sotto can know, live: right / none | 97.3% / 1.3% | 97.2% / 1.3% | 89.4% / 7.9% | 96.5% / 2.2% |
| after the call | 97.7% / 1.0% | 97.4% / 1.1% | 89.8% / 7.7% | 96.8% / 1.6% |
| Words under a wrong name, live / after | 2.7% / 2.6% | 3.2% / 2.8% | 4.8% / 4.5% | 3.1% / 3.7% |
| From a word to its name: median, 9 of 10 | 7.8 s, 20.7 s | 9.1 s, 23.0 s | 9.0 s, 19.4 s | 7.8 s, 21.4 s |
| of which the text itself takes | 4.3 s, 13.8 s | 4.6 s, 15.0 s | 3.9 s, 12.7 s | 4.0 s, 13.6 s |
| Named words whose name changed later | 0.6% | 1.3% | 2.4% | 0.8% |

- **After the call** there is 0.1 s of voice work left (0.9 s in a Debug build). Following a recording gives the same voices as hearing it whole (`--voice-eval same`): identical for 69 of 72 development recordings, and one or two 20 ms frames of rounding apart in the other three, so nothing is lost by reusing it. Hearing a 49 minute call from the start takes 9 s in a Release build and 36 s in Debug. The 86 s above were measured in Debug.
- **Cost**: about 35 s of work per recorded hour, 1.4% of one processor core, and about 215 MB of memory for the whole test process through a 49 minute call in real time, 323 MB at its highest. The speech model was not loaded in that run.
- **Model**: the one already used after the call (`fast128`), so no new download. Its answers come every 10 seconds. A line that clearly sounds like one known voice shows it earlier; without that, names take 11 s (median) and never change, with a loose rule 5 s and 4% of the words change.

## What is compared

The recordings are the [AMI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/corpus/) (CC BY 4.0): real meetings with a headset per person, a microphone on the table and hand-made word timings. The same people meet in sessions a to d. The development set has 18 meetings, the test set 16, with no people in common.

| Situation | Microphone | Call |
|---|---|---|
| Call, headset | one person's headset | everyone else, sent through Opus at 20 kbit/s |
| Call on speakers | the same, plus the call coming back 80 ms late with a room on it | the same |
| Room, table mic | the far-field microphone on the table | nothing |
| Room, near mics | all headsets mixed | nothing |
| Mixed | two people, with a synthetic room | the other two, through Opus |
| Met on a call, then in a room | first the call, later the table microphone | first the call, later nothing |

| Method | Who said it | Who that is |
|---|---|---|
| Today (up to 0.2) | microphone is you; call split by voice, whole stretches | one averaged print, fixed distance |
| Voice prints | both sources by voice, word by word | several prints per person |
| Cadence only | the same | speaking rate, pauses, pitch, loudness rhythm, turn length |
| Prints and cadence | the same | both |

All methods get the same transcript, and run through the same store and finishing steps as a real meeting. Your voice is learned from short solo clips of another session, standing in for dictations. People are learned in the first session where they meet, and should be recognized in the later ones. Half of them are never introduced and must stay unnamed; a second pass swaps the halves.

- **Words wrong**: heard words are paired with the reference (same word, within a second), each source on its own, so a call word shown twice counts twice. Each label then stands for at most one person, chosen to favor the method. The rest is wrong.
- **People wrong**: meetings where the number of people is off.
- **Not me, missed me**: words shown as "Me" that someone else said, and your words shown as someone else's.
- **Right, wrong, unnamed**: per person and later meeting. Someone whose words ended up in another person's named voice counts as wrong.
- **Hidden**: words said at the microphone that were hidden as an echo by mistake.

## Limits of the comparison

- The headset recordings are cut to when their wearer talks, so there is less background talk than in life. The echo, the second room and the call are simulated.
- AMI is English, in three rooms, with each person on the same kind of microphone every time. Real voices will vary more between meetings, so expect more voices left unnamed than here.
- Both diarization models were trained on meeting speech that probably includes AMI's training meetings (not the ones scored here).
- AMI's files name the wrong people in IB4002: a "female" speaker talks at 110 Hz and a "male" one at 186 Hz, and all four voices match IB4001 in a shuffled order. The preparation script corrects it.
