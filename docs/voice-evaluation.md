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
