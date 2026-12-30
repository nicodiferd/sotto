# The whole way, 0.3 against 0.4

Every part of a dictation has a benchmark of its own. This one asks the only question that counts for whoever dictates: is the text that arrives ready to send?

## Repeat it

Needs the clips from [dictation-evaluation.md](dictation-evaluation.md). The made-up dictations of the cleanup benchmark are read by macOS voices the first time.

```bash
S=build/Build/Products/Release/Sotto.app/Contents/MacOS/Sotto
$S --selftest --bench whole --tag <name> --show 20              # 0.3 against 0.4
$S --selftest --bench whole --tag <name> --variants 4.0,each    # 0.4 without each feature in turn
scripts/whole_pass.sh <name> quality      # the final half, 0.3 against 0.4
scripts/whole_pass.sh <name> times        # release to text for 5, 15, 40 and 150 words, spoken in real time
```

A run stops after nine minutes (`--minutes`) and the same command goes on. Results are kept per clip under the tag: after a change to the code, use another one.

## What is compared

- **3.0**: every switch off, Parakeet v3, the dictionary step and the cleanup prompt of 0.3.
- **4.0**: every switch as it comes.

Both go through the real steps in their real order: hear, spoken forms, Directory, cleanup, fit to the cursor. The paste is left out. Each dictation has a Directory of about 235 words, an app, and a place to type: a new line, after a sentence, in the middle of one with or without text behind it, or a terminal. Work (`talk`, `jargon`, `code`) goes to a coding app or a terminal.

## What is counted

- **Ready to send**: nothing to touch. The content words, numbers, negations and swear words are those that were meant, no filler is left, Directory words, commands and paths are written as they should be, and the text fits where it goes (space, capital, period).
- **Meaning changed**: content words lost or added, another number, a negation gone or new, a Directory word nobody said. Mistakes of the speech model count too: the reader cannot tell who made them.
- **Words lost**: content words that were meant and are not there.

The marks are rules, not a judge. A good text in other words counts as rough or harmful, in both columns alike.

## The final measurement

2026-12-27, the finished code of 0.4 (cc8a7b6), Release build, tag `final`. The final halves: 299 public clips and 81 made-up dictations read by two voices each.

| 481 dictations | 3.0 | 4.0 | Difference |
|---|---|---|---|
| Ready to send | 26.0% | 58.6% | 33 points better (28 to 37) |
| Ready, the text alone | 56.8% | 63.0% | 6 points better (3 to 10) |
| Meaning changed | 34.9% | 32.8% | 2 points better, could be chance |
| Content words lost | 5.2% | 4.3% | 0.8 points better (0.2 to 1.5) |
| Word error, public clips | 10.2% | 8.8% | not tested for chance |

170 dictations are ready with 4.0 and were not with 3.0, 13 the other way round. Most of the first row is the space, the capital and the period where the text meets what is there. How often that matters depends on where one dictates: a third of these dictations go to a new line or a terminal, where 3.0 has no trouble. "The text alone" leaves it out.

**Worse than in the first pass.** That one (2026-12-26, code of 9868345, same dictations) said 61.3% ready, 62.4% with the marks of today. Now it is 58.6%, 3.7 points worse (1.7 to 6.0). 22 dictations lost it and 4 won it; 18 of the 22 only because the first word keeps its capital in the middle of a sentence ("I also wanted to say that Pay the bill"). That was decided in 5afa940: only words from a fixed list get a small letter, so that Slack, Swift and Will keep their capital. "Pay", "Fix", "Reply", "Switch" and "Return" are not on the list. The text alone did not change (63.2% and 63.0%).

| Ready / meaning changed | 3.0 | 4.0 |
|---|---|---|
| talk (25) | 6 / 17 | 8 / 16 |
| whisper (30) | 6 / 13 | 12 / 14 |
| jargon (70) | 34 / 19 | 49 / 16 |
| code (35) | 1 / 29 | 2 / 29 |
| accents (45) | 15 / 15 | 30 / 15 |
| quiet (20) | 5 / 6 | 15 / 5 |
| noise (20) | 4 / 7 | 12 / 6 |
| silence (12) | 9 / 3 | 12 / 0 |
| swearing (12) | 3 / 3 | 8 / 2 |
| names (18) | 0 / 12 | 9 / 8 |
| sound-alikes (18) | 8 / 4 | 12 / 4 |
| spoken forms (14) | 6 / 3 | 10 / 4 |
| made up (162) | 28 / 37 | 103 / 39 |

Every kind is ready more often with 4.0. The meaning changed one or two times more often in whispers, spoken forms and the made-up ones, too few to say anything.

## From release to text

Milliseconds from the release of the key to the text that is ready to paste. The 0.2 s that the recording still runs on are in it, the paste itself is not. Made-up dictations played into the real controller as fast as they were spoken, each run less than two minutes, 3.0 and 4.0 in turn, no other benchmark or build of Sotto at the same time:

| Words | 3.0 median | 3.0 slowest tenth from | 4.0 median | 4.0 slowest tenth from | Takes each |
|---|---|---|---|---|---|
| 5 | 524 | 544 (up to 704) | 243 | 388 (up to 399) | 20 |
| 15 | 674 | 749 (up to 764) | 531 | 577 (up to 625) | 21 |
| 40 | 1,079 | 1,222 (up to 1,234) | 754 | 923 (up to 944) | 12 |
| 150 | 2,667 | slowest 2,739 | 1,368 | slowest 1,810 | 3 |

4.0 is faster at every length. With 40 words there are only two texts, and 4.0 takes about 0.6 s for one and 0.9 s for the other, so its median lies between two groups. With 150 words three takes give no slowest tenth.

The Mac was in use by other projects: the load over the last minute was between 2.4 and 8.6 when a run began, once 18.2 (15 words, 3.0, second round). The times of that run are not left out.

## Without each feature

Not measured again: these numbers are from the first pass, the code of 9868345. The first row is too high for the finished code, because fewer first words get their small letter now. The tuning halves, 483 dictations: a choice between two versions is never made on the final half. In points of dictations that are ready to send and that say something else.

| Without | Ready | Meaning changed |
|---|---|---|
| Fit the sentence around it | -29.8 | same |
| Never change what you meant | -3.3 | +2.9 |
| Cleanup that learned from examples | -3.1 | -0.2, could be chance |
| Better speech model | -2.9 | +2.7 |
| Better at Directory words | -2.3 | +2.5 |
| Decide sound-alikes by meaning | -1.0 | +1.2 |
| Symbols and line breaks as you say them | -0.6, could be chance | same |
| Leave clean sentences alone | -0.2, could be chance | -0.2, could be chance |
| "Scratch that" and "never mind" | -0.2, could be chance | +0.2, could be chance |
| Long dictations in pieces | same | -0.2, could be chance |
| Names on screen, A style for each app | same | same |

No feature costs more than it brings, so none was switched off. The last ones are not shown to help here: few of these dictations are long, two have names on the screen, and a missing period in a chat is not marked.

## Who changed the meaning

"Meaning changed" mixes what the speech model misheard with what a later step did. So the text is kept after every step and compared with what was meant. Final halves, the 469 dictations with speech in them:

| Dictations, 3.0 / 4.0 | Heard wrong | Heard wrong, more wrong by a step | Heard right, made wrong by a step | Put right by a step |
|---|---|---|---|---|
| whisper (30) | 13 / 14 | 0 / 0 | 0 / 0 | 0 / 0 |
| noise, quiet (40) | 10 / 11 | 3 / 0 | 0 / 0 | 9 / 13 |
| accents (45) | 8 / 13 | 4 / 1 | 3 / 1 | 1 / 0 |
| talk (25) | 8 / 14 | 4 / 1 | 5 / 1 | 1 / 0 |
| jargon (70) | 18 / 16 | 0 / 0 | 1 / 0 | 13 / 16 |
| code (35) | 19 / 23 | 10 / 6 | 0 / 0 | 1 / 0 |
| made up (224) | 46 / 49 | 3 / 0 | 5 / 3 | 8 / 7 |
| **all (469)** | 122 / 140 | 24 / 8 | **14 / 5** | 33 / 36 |

By step: cleanup 32 and sound swaps 6 with 3.0, cleanup 10 and spoken forms 3 with 4.0. In 4 more of 3.0 and 5 of 4.0 something that was taken back is still there. On the tuning halves, with the code of the night before, it was 24 / 4 made wrong and 21 / 4 made more wrong of 471.

The 13 of 4.0, read by hand. Real mistakes:
- "Park the car behind the house in front of the house" loses the second place, the one that was meant (cleanup, both voices). In the first pass both places stayed.
- "Openindex.ts", misheard, becomes the Directory word "OpenCode.ts" (cleanup).
- "um like the switches, like we use buttons" loses the switches (cleanup).
- "airpins" becomes "airpings" (cleanup), in a text that was misheard already.
- "NICO.E L I S at personal mail" becomes "NICO.E lis@personalmail" (spoken forms), an address that was misheard already.

The other seven are marks that are too strict or a matter of taste: letters spelled one by one written as a word, "letting" to "let", "I think" dropped, a question mark, addresses put together rightly from what was misheard.

## Are the marks right?

20 dictations marked "meaning changed" in 4.0 and 20 marked "ready", drawn by chance and read by hand:
- Meaning changed: 17 right, 2 too strict ("Mum" and "Mom", "acknowledgment" and "acknowledgement"), 1 cannot be told (the clip holds more speech than its transcript). Of the 17, 16 were misheard (names, tools, addresses, "cash" and "cache") and 1 was cleanup.
- Ready: 19 right, 1 too kind: "Yeah" with a capital in the middle of a sentence. The transcripts of `accents` have no capitals, so a wrong one is not seen there. That favours 3.0: among 16 such clips it has 13 of these capitals, 4.0 has 3.

`--read` prints each case with the text before and after the step. `--text "one|two"` takes made-up sentences through the steps.

## Limits

- The made-up dictations are read by macOS voices, which misread names and pronounce "um" as a word.
- `code` is hardly ever ready (1 and 3 of 35): these are long texts with addresses, numbers and file names, and one mistake is enough.
- The fit is judged by rules written next to it. The rules were not fitted to these dictations.
- The projects, snippets and corrections of the owner are not part of this.
