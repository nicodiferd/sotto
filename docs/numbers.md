# Numbers

What the What's New page and the release notes say in numbers, with how each was measured. Every number is from a set that was not used for tuning, unless it says otherwise. The test sets are public recordings and texts, made-up calls and synthetic voices. Nobody's own dictations are in them, so none of this says how it goes for you: Quality, in Settings, counts that on your Mac.

"3.0" is Sotto 0.3.0. The pages under [docs](.) have the methods and the commands.

## All of it together

From the sound to the inserted text, 481 dictations kept aside, final run on commit cc8a7b6 ([method](whole-evaluation.md)).

| | 3.0 | 4.0 |
| --- | --- | --- |
| Ready to send without a touch | 26.0% | 58.6% |
| The text alone is right, wherever it goes | 57% | 63% |
| Content words lost | 5.2% | 4.3% |
| Heard right, then made wrong (of 469) | 14 | 5 |
| Meaning changed | 35% | 33%, can be chance |

Most of the first row is the space, the capital and the period where the text goes in. An earlier run had 3.7 points more.

## Hearing

- Words wrong: 9.1% before, 7.5% with all of hearing (319 clips; 1.80 points better, 95% interval 0.88 to 2.75).
- Commands, addresses and numbers as typed (164 in 35 clips): 33% with the old speech model, 60% with the better one, 68% with spoken symbols too.
- Directory words right (129): 62 in 3.0, 94 with the comparison by look and sound, 100 with a question to the cleanup model about doubtful ones. One dictation in eleven waits about 0.2 seconds for that. Put where nobody said them: 8 before, 0 now.
- Long dictations: 118 ms left to do when the key goes up, 230 before, the same text in 55 of 55 clips.
- Last word lost: 9 of 170 clips in 3.0, 14 with the shorter wait after the key, which can be chance. That switch is off.

More: [dictation-evaluation.md](dictation-evaluation.md).

## Cleanup

- Ready to send in Tidy: 73% before, 85% now (81 made-up dictations, p 0.02).
- Meaning kept in Tidy: 91% before, 96% now (the same 81, p 0.22, so it can be chance). On 297 public questions with slips of the tongue: 64% and 82%.
- From the heard text to the cleaned one, Release build: 40 words in 0.52 s instead of 0.71, 150 words in 0.63 s instead of 1.95 (3 to 8 made-up texts per length, one round).
- Two dictations of 1,500 and 4,000 words: 3.0 gave up on both, now both are cleaned.
- A wrong day, name or product that reads well (4.2, 22 made-up dictations written to be hard and kept aside, run twice with 4.2, with the same counts): 9 of 22 in 4.1, 0 now, in Tidy and in Rewrite. The share compares versions, it is not how often it happens.

More: [cleanup-evaluation.md](cleanup-evaluation.md).

## At the cursor

- Texts that fit their place: 53 of 103 before, 103 now. This is the table the rules were written with, so a check and no estimate.
- Names on the screen heard right: 21 of 60 without reading them, 42 with. No ordinary word changed in 426. Synthetic voices, and the test handed the names over.
- "Send it" at the end of a message: found 8 of 8, sent by mistake 0 of 18. Texts, not speech.
- Pasting and reading a field were tried in a hidden window with real Accessibility. Learning from what is corrected in another app was not seen working in real apps.

## Personal

- Project names written wrong: 73.6% before, 56.9% now; the unusual ones 87.5% and 37.5% (72 sentences in synthetic voices).
- Names of people in a meeting written wrong: 95.6% before, 75.6% now (36 lines in synthetic voices).
- Wishes about style not followed: 88% before, 44% with About Me (16 texts). Words lost: 0% and 4% (22 texts), which can be chance. That switch is off.
- Sent mail: [personal.md](personal.md).

## While dictating

- The words shown while you talk cost nothing: the text came 61 ms after the release without them, 58 ms with them (10 runs, one synthetic voice).

## Screens

Counted in the smallest window, 3.0 against 4.0.

- Row 5: things to act on in Home without scrolling, 0 and 7.
- Row 6: to copy the last dictation, 2 clicks and 1 key.
- Row 7: the longest page of Settings, 2,622 points and 637; its help, 508 words and 118.
- Row 9: keys shown in the menu bar, none and 11.
- Row 10: the faintest text in Sotto's own colours, 1.9 to 1 and 4.9 to 1 against its background.

## Meetings, captions and voices

[notes-evaluation.md](notes-evaluation.md), [captions.md](captions.md), [voice-evaluation.md](voice-evaluation.md), [todo.md](todo.md).
