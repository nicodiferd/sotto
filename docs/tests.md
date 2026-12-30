# Tests

The Tests page (Settings, About, Tests) tries two ways of a small thing in turn and says which did better. In the code a test is a `Trial` (`Sotto/Core/Trial.swift`); the page says only "test". This page holds what the screen no longer explains.

## What is counted

A dictation counts as "unchanged" when Sotto could check it and the text was pasted and left as it was (`Fate`, with `watched`). Cancelled, nothing heard, not pasted, edited, undone or dictated again is not unchanged. Where nothing can be checked, as in a terminal, the dictation is counted as "unknown" and is in no percentage.

A test never writes a setting. The side is drawn at key down and saved with the dictation before anything depends on it. Changing the setting a test is about, or turning everything off, ends it.

## When it decides

- Nobody looks before each way has 200 dictations, then once every 100, up to 1,000 (`TrialRule.firstLook`, `every`, `limit`).
- When both ways are the same, about 5 tests in 100 still name a winner.
- A test by dictation also ends early when one way is 30% slower, or its cleanup is skipped twice as often, far beyond chance. A test by day has no such rule: a slow day has too many other reasons.
- One test by day and one by dictation can run at a time, so that it stays clear which of two made a difference.
- By day the owner sees the side anyway, so the page names it. By dictation no screen or report names the side while the test runs.

The rule was fixed before the first dictation. Change it only with the 3,000 made-up runs in `ScreensTests`, which call `decide` after every dictation.

## Which is better?

The same dictation is cleaned up two ways just now, from what was heard, with the steps every dictation goes through and the Directory as it is now. Names that were on the screen at the time are no longer known. The sides are shuffled and unlabelled, and one pair of each sitting comes a second time with its sides swapped.

The count is looked at after 47, 85 and 194 picks (`BlindRule.looks`). A side wins a look only when chance alone would do it less than once in 60 tries, so the three looks together stay under one false winner in 20. A true 70 to 30 preference is found by 47 picks more often than not, and by 85 nearly always.

## What is kept

Only ids, dates, counts and times, on this Mac. Those of a dictation go with it. The sums of an ended test stay until it is cleared. "Which is better?" keeps the counts and the ids of dictations already shown, so that none comes twice: never a text. Delete All Data removes everything.

`Sotto --trials` prints the same numbers, read-only.
