# How well dictations are heard

What a dictation gets wrong before cleanup sees it, measured on public and made-up clips, 0.3 against 0.4. This page says what was compared, what helped, what did not, and how to do it again.

## Repeat it

Needs about 1 GB of disk, [uv](https://docs.astral.sh/uv/), and the AMI clips from [voice-evaluation.md](voice-evaluation.md). Everything lands in `~/Library/Caches/sotto-eval`; nothing goes into the repository or the app.

```bash
# 1. Fetch the clips, mix noise in, let macOS voices read the made-up sentences (about 5 minutes, once)
uv run --with pyarrow --with soundfile --with numpy --with scipy scripts/dictation_eval_prepare.py

# 2. Compare (about a minute per speech model the first time, seconds after that)
S=build/Build/Products/Release/Sotto.app/Contents/MacOS/Sotto
$S --selftest --bench dictation --split tuning --variants v3+boost,ultra+judge+forms
```

A variant is a speech model and the steps after it, joined with `+`: `v3` or `ultra`, `boost` (0.3's dictionary step), `names` (0.4's, without questions), `judge` (with questions to the cleanup model, which it loads), `forms` (spoken symbols). `v3+boost` is 0.3, `ultra+judge+forms` is 0.4. `--set code,jargon` takes some of the sets, `--types 1` shows every kind of entity, `--by-set 1` compares set by set, `--show 20` prints clips with something wrong. Recognition is kept per clip and model.

Tune on `--split tuning`. `--split final` is for a number that gets reported, never to choose between two versions.

More: `--bench ordinary` (what the rules do to ordinary speech, below), `--bench early` (listening ahead against one pass), `--bench stall` (how long the main thread is busy at a time meanwhile), `--bench names-speed` (how long looking for Directory words takes), `--bench tail` (the end of a recording), `--bench cutting --split validation` (meeting stretches).

## The clips

638 clips, 136 minutes, half for tuning and half for the final number. Speakers of `code` and `accents` are never in both halves.

| Set | Clips | What it stands for |
|---|---|---|
| talk | 50 | Prompts dictated to a coding agent, 5 to 60 s |
| jargon | 140 | One sentence around the name of a tool, library or product |
| code | 70 | Commands, addresses, paths, numbers read out loud at work, 85 speakers |
| accents | 90 | Spontaneous speech from AMI headsets, a third or more not native |
| whisper | 60 | Whispered sentences |
| quiet | 40 | Jargon clips lowered by 20 or 30 dB towards a fixed room noise |
| noise | 40 | Jargon clips with a cafe or a kitchen at 10 or 5 dB |
| silence | 24 | Only noise. Every word written is invented |
| swearing, names, alike, forms | 124 | Made up, read by macOS voices: swearing; Directory words; ordinary words that sound like them; spoken symbols and sentences that only look like them |

Each clip is heard with a Directory of about 235 words, 191 of which nobody says anywhere.

`talk`, `jargon`, `whisper`, `quiet` and `noise` are one Irish man reading into a phone. A gain there may be a gain for his voice; `code` and `accents` are the check on that.

## What is counted

- **Word error**: words wrong, missing or added, of the words said. Numbers are compared as digits, fillers are ignored.
- **Entities found / written right**: in `code`, the value can be read off in any form / it is typed as it should be (`--dry-run`, not "double dash dry dash run").
- **Directory words right**: written exactly as the Directory has them.
- **Wrong swaps**: Directory words that a step put where they were neither said nor heard.
- **Words from silence**, **swear words kept**, **came back empty**.
- **Time**: from the end of the recording to the text before cleanup, without questions to the cleanup model.


## Results

The final half, run once after the first version was settled on the tuning half (2026-12-26, Release build, Apple M5 Pro on a busy evening). FluidAudio 0.18.5.

| | 0.3 | Ultra alone (with 0.3's dictionary step) | and Directory words | and spoken forms | 0.4, with questions |
|---|---|---|---|---|---|
| Word error, all clips | 9.1% | 8.8% | 8.4% | 7.3% | **7.2%** |
| Word error, every set counted the same | 8.3% | 7.7% | 6.7% | 6.6% | **6.3%** |
| Entities found | 70.1% | 79.3% | 79.9% | 82.9% | **82.9%** |
| Entities written right | 32.9% | 59.8% | 59.8% | 68.9% | **68.9%** |
| Directory words right, of 129 | 62 | 68 | 103 | 103 | **111** |
| Wrong swaps per 1,000 words | 0.87 | 0.77 | 0.22 | 0.22 | **0.22** |
| Words from 12 clips of noise | 2 | 0 | 0 | 0 | 0 |
| Swear words kept, of 13 | 9 | 11 | 11 | 11 | 11 |
| Milliseconds, median and slowest tenth | 98 and 560 | 150 and 631 | 93 and 373 | 92 and 375 | 101 and 513 |

0.4 against 0.3: 2.12 points fewer words wrong, 95% between 1.19 and 3.09 (79 clips better, 36 worse).

**This table is from the first version of the rules.** What the version of today does, and which part of it brings what, is the next one. In the first table the step from 32.9 to 68.9% looks like the work of the spoken forms. Most of it is the speech model.

The same final half with the rules of 2026-12-27 (its third run). All with 0.3's dictionary step, except the last column:

| | 0.3 | The speech model alone | The spoken forms alone (with the old model) | Both | 0.4 |
|---|---|---|---|---|---|
| Word error, all clips | 9.1% | 8.8% | 8.7% | 7.9% | **7.5%** |
| Points better than 0.3 (95%) | | 0.50 (-0.22 to 1.22) | 0.57 (0.10 to 1.07) | 1.40 (0.52 to 2.29) | 1.80 (0.88 to 2.75) |
| Commands, addresses, numbers found | 70.1% | 79.3% | 66.5% | 80.5% | **81.7%** |
| The same, written right | 32.9% | 59.8% | 41.5% | 67.7% | **68.3%** |
| Directory words right, of 129 | 62 | 68 | 62 | 68 | **100** |
| Wrong swaps | 8 | 7 | 8 | 7 | **0** |

The 164 commands, addresses and numbers are in 35 clips. The speech model alone brings 27 points, the spoken forms alone 9, and 8 to 9 on top of the better model. The model writes amounts, phone numbers and percentages as digits by itself; the forms bring addresses, paths, variables, commands and times. In words wrong the model alone could be chance.

By set, 0.3 against the first version of 0.4: talk 3.7 and 3.7%, whisper 10.6 and 11.5%, jargon 5.9 and 4.5%, code 12.8 and 9.5%, accents 6.0 and 8.5%, quiet 7.5 and 4.7%, noise 11.5 and 2.4%, swearing 5.1 and 3.1%, names 11.3 and 6.4%, alike 3.7 and 4.5%, forms 12.9 and 10.2%.

Three things to know when reading this:

- `accents` got worse here (12 clips worse, 2 better) and better on the tuning half. Asked again on 600 other AMI clips, Ultra was 9.0% and v3 9.4%: 0.42 points better, between 0.92 better and 0.02 worse. Much of the difference is stutters, which one of the two writes down and the other does not.
- None of the swear words that are missing was masked or softened: they were misheard from a synthetic voice, by both models.
- The tuning half gave 9.1 to 6.0%, 57 to 116 of 128 Directory words and no wrong swap. The weights were fitted there, so the final half is the honest number.

**Questions to the cleanup model** (first version; today fewer are asked, see below). When a word may or may not be from the Directory, Qwen3.5 4B is shown the 25 words on both sides and asked for A or B. It writes nothing: what counts is how far it leans to one letter. Asked once, it chose the second answer 90 times out of 90, whatever that was. Asked a second time with the answers swapped, and the two leanings added to how alike the words are, 80 of 90 doubtful places came out right (each judged by weights fitted without it), against 72 without the model. It asked 39 times in the 319 tuning clips, about once in eight dictations or four times per 1,000 words, and a question took 255 ms (median, slowest tenth 409). While a long dictation goes on, doubtful words are asked about as soon as 25 more words have been said, so only the last ones wait for the end.

**Listening ahead** (`--bench early`, the 55 clips of `talk` and `code` over 10 s): the text was the same as from one pass in 55 of 55, and at the end 118 ms were left instead of 230 (median). Finished sentences handed to cleanup held 75% of all words; in 50 of 53 clips the final text began with exactly them.

**Quiet speech** (`--bench empty`, the 50 quiet and whispered tuning clips lowered further towards the noise of a quiet room): nothing came back empty at 6 and 12 dB less, 3 of 50 at 18 dB and 11 of 50 at 24 dB. There the voice is no louder than the room. Hearing those once more with more silence around them, a raised level or the other speech model gave text for most, with at most 15% of the words right. So a recording is only heard again by itself when `Room` finds a voice in it, which was the case in none of those: a second try that is let through everywhere would mostly invent. When it is made, it is made with a raised level and more silence, the way that brought most. In 42 recordings without a voice that wrote words in 1.

**Meetings cut in shorter stretches** (`--bench cutting --split test --minutes 8`, the same for the first cut and today's, which also hears a clipped word right after a cut; one AMI meeting from each of four groups, Ultra both times): table microphone 26.0 to 20.9% word error (4,173 words), the same made quieter as if from further away 76.6 to 49.8%, headset 15.4 to 14.8%. In ten minutes of kitchen and cafe noise both wrote 5 words nobody said to Sotto (quiet stretches the model is hardly sure of are left out; without that it would have been 10). Who said what stays the same: on six development meetings the words on the wrong person went from 1.8 to 1.9% (call), 4.2 to 3.8% (table), 3.0 to 3.1% (near), 1.5 to 1.6% (mixed) and 1.9 to 2.3% (on speakers), with the same names given and none wrong.

## Ordinary speech stays as it was said

A missed improvement is a small annoyance, a changed meaning is a reason to throw a feature out. A second review found that the first version of the rules above did change meanings: "a very good idea" with an Avery in the Directory became "Avery good idea", "these results underscore the need" lost a word. `--bench ordinary` counts that. It runs every rule (Directory words, project and screen names, spoken forms, spellings) over 1.3 million words nobody dictated as code: everything said in the AMI meetings, the same kind of talk as the speech model writes it, Disfl-QA questions, and prompts. Loaded are a Directory of 234 words, many of them ordinary English (Will, Linear, Notion, Things), 47 more from a project and the screen, and that project's types and files. It takes seconds and no model.

```bash
uv run scripts/ordinary_text_prepare.py            # once
$S --selftest --bench ordinary --half read --list 100   # read every kind of change
$S --selftest --bench ordinary --half count             # the number, on the other half
```

| Changes per 10,000 words | First version | After the second review | Now | Now, on the half nobody read |
|---|---|---|---|---|
| Prose | 29.4 | 0.26 | 0.19 | 0.15 |
| AI apps, terminals, editors | 43.6 | 0.34 | 0.26 | 0.24 |
| Questions to the cleanup model | 107 | 3.4 | 1.8 | 2.0 |

These are all changes, right ones included. On the half that is read there are 17 in terminals: about half are addresses and folders that were really read out ("example dot com"), the others are letters spelled in a meeting, capitals in a package name ("node-Postgres") and two names.

The rules behind it: a symbol word becomes a symbol only when what stands beside it is itself something one types. That is a file or web ending, a path or a folder a path begins with, a command line, digits or codes, or a word that says a name is coming ("branch", "called"). A third review showed why it has to be that way round. The rules before asked whether the words beside it were plain English, and a tool, a company or a person is not: "we should slash Vercel spending" became "We should/Vercel spending". This benchmark did not notice, because its texts hardly speak about tools. The same goes for marks: a list of adjectives never ends, so a spoken comma, period or question mark counts only where one can stand, without an article up to three words before it, and a question mark only behind a question. One comma alone counts after a greeting, quotes only in pairs, "period" only next to other spoken marks. "Double dash" is a flag behind a command, before a known flag or in a longer one, and otherwise two dashes somebody talks about. An address needs a mailbox that is spelled as one, or a sentence that gives it ("my email is"): "an email from Ben at stripe.com" stays. A word with a file ending is never swapped for a Directory word. Common words are never a name, whatever they sound like; a plain word with the very letters of a name is left to the cleanup.

What that costs: a spoken question mark or comma after "the" stays a word ("what is the status question mark"), "add double dash canary" stays when no command stands before it and nothing calls it a flag, and "object dot method" needs a cue. On the final half it cost nothing that can be seen: 68.3% written right before and after, Directory words 101 and 100, word error 7.4 and 7.5%.

The cleanup model is no judge of capitals. Asked about plain words with the letters of a tool's name ("the sentry sat on duty"), it said the tool in 42 of 102 ordinary sentences, so it is not asked any more. For the rest a plain word needs a clearer answer than a word that is no English. Of 29 questions that a sample of the ordinary texts still raised, the model answered 7 wrong, at most 0.5 per 10,000 words on top of the table. Three of the 7 are "U_V_", which is how the meeting transcripts note letters and no speech model writes, and two are words that count as plain English since then ("codecs", "numbers/"). The two that are left: "code M L" to CoreML, and a Dmitry who became Dmitri.

What the second review cost, on the final half of the dictation clips (its second run, so read it next to the first): Directory words right went from 111 to 101 of 129 (95 without the cleanup model, 62 in 0.3), wrong swaps from 2 to 0, entities written right from 68.9 to 68.3%, word error from 7.2 to 7.4% (0.3: 9.1%; 1.93 points better, 95% between 1.00 and 2.89, 75 clips better, 40 worse). A question takes 211 ms (slowest tenth 223), one in eleven dictations has one.

`--selftest --only ordinary` is the small version with fixed sentences, both ways: about 325 that must stay word for word in every mode, about half of them from the third review and after it, and 58 that must still come out typed.

## A tool that sounds like an ordinary word

"Ask cloud to fix it": the speech model writes an ordinary word with full confidence, and the rules above leave ordinary words alone. In AI apps, editors and terminals (nowhere else) a word is now asked about when it sounds like a Directory word the owner says all the time (`Listening.often`: a weight of 3 in the last weeks, or pinned; no people). Nothing changes without an answer.

```bash
uv run scripts/sound_pairs_prepare.py                                  # 150 made-up pairs, read by eight macOS voices
$S --selftest --bench sound-pairs --split tuning --list 1
$S --selftest --bench sound-pairs --ordinary 300                       # the same questions about ordinary texts
```

The question is another one than for doubtful words. The model sees both versions of the whole sentence and says which one makes sense. On the tuning sentences with the word written in place of the name, a name leaned further than an ordinary word in 98 of 100 pairings. The question with a marked word reaches 86. Places that were asked about before keep the old question: the new one lost three of them.

| Names right / ordinary sentences changed | As in mail and prose | In AI apps, editors, terminals |
|---|---|---|
| tuning, 73 pairs | 40 / 0 | 46 / 0 |
| final, 77 pairs, run once | 47 / 2 | 54 / 2, the same two |
| Questions per dictation (final) | 0.18 | 0.46 |
| Time where one is asked, median (final) | 223 ms | 145 ms |

Every one of these sentences was made to be mistaken. In ordinary texts such a question comes about five times in 10,000 words, and of 291 of them 4 put a name where none was meant: 0.07 changes per 10,000 words, on top of the 0.29 the rules make there. Limits: synthetic voices, which the model hears "Claude" from rather well; of the 19 names four are only in the final half, three only in the tuning half and twelve in both. The 98 and 86 were counted with the same model outside the app.

## Letters spelled in a row

"K, R, A, F, T" and "K-R-A-F-T" are one word: in capitals, as a name behind "name", or as the same word stands next to it. Not when they count (A, B, C), are a choice ("option A, B or D"), are an abbreviation, or, in prose, are only three and nobody said that something is being spelled. The `code` set wants such words letter by letter, so its numbers got worse by definition: spelled sequences "written right" 3 to 0 of 13, word error of the set 9.9 to 11.4%, of all clips 7.6 to 8.3% (Ultra, rules only). References and product codes gained one each. On the tuning half the spelled words are the only thing that changed. `--bench ordinary`: prose the same (0.17), agents and code 0.27 to 0.29 (one spelled word).

## What did not help

- **Listening again with a second model.** 0.3 used one to check Directory words against the sound. Given how alike two words look and sound, how sure the speech model was, and whether the written word is plain English, the sound added nothing that could be measured (155 against 158 of 193 words found at the same number of mistakes). It is no longer loaded, which saves 100 MB of memory and 30 ms.
- **`melChunkContext`** with Parakeet Ultra: 8.2% with and without. With v3 it was 0.3 points better, which could be chance.
- **Making quiet recordings louder** first: 0.17 points better on whispered, quiet, noisy and accented speech together, which could be chance (5 clips better, 2 worse). The model levels its input by itself.
- **Number rules from FluidAudio** (`TextNormalizer`): Ultra writes numbers, money, dates and percentages by itself. On its text the rules mostly did harm ("2.5 million" to "2.5 1000000", "the first thing" to "the 1st thing").
- **A shorter wait after the key is released.** Stopping by the meter instead of after a fixed 0.2 s waits 0.11 to 0.14 s when the voice had already ended, and lost the last word 14 times instead of 9 in 170 when the key came up 0.1 s too early. That is a tie, so it is there but switched off.

- **Leaving out words that noise made up.** On the tuning half, 4 of 12 clips of pure noise still give a few words with 0.4 (5 with 0.3), on the final half none. The model's own sureness catches two of the four ("So they" at 0.50, against 0.81 for the least sure real clip), and the two in French look as sure as speech. There are no very short real dictations here to show that an unsure "Okay" would survive, and a lost word is worse than an invented one, so nothing was built.

## Limits

- Nothing here is the owner's voice, microphone or Directory. The clips come from phones and headsets.
- Made-up sentences are read by synthetic voices, which misread some names.
- The weights in `NameChooser` were fitted on 90 or so missed words, most of them software. People's names are few (18 made-up sentences a half).
- A model that writes "Traffic" for "Traefik" with full confidence is only corrected when the sentence gives it away.
