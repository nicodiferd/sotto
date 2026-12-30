# What Sotto knows about its owner

Where each part lives, for whoever changes it. Everything here has a switch in `PersonalFeatures.swift`, and with all of them off a dictation comes out as in 0.3.0 (`--selftest --only personal` checks that).

| Part | Files | Kept |
| --- | --- | --- |
| Uses of words, proposals, what was declined, snippets, About me, learner bookmarks | `PersonalStore.swift` | One sealed row each in the table `personal`. 0.3.0 does not know it |
| Which words are listened for | `WordUse.swift` (`Listening`) | Counts per entry id |
| The project of the moment | `ProjectReader`, `ProjectContext`, `ProjectWords` | In memory only |
| New words once a day | `QuietLearner.swift` | Bookmarks and fading counts. Never a copy of other apps' data |
| A style per app | `AppProfile.swift`, `AppPlaces.swift` | Settings, by bundle id or site name |
| Snippets | `Snippets.swift`, `PersonalStep.swift` | Sealed |
| Undo and join in the Directory | `StoreUndo.swift` | A deleted entry stays on disk for ten seconds |
| Learning once from sent mail | `Services/Mail/`, `MailHabits.swift`, `MailLearned.swift`, `MailSheet.swift` | Directory entries with the source `mail`, and one sealed row: ids of those entries, how mails are laid out, the owner's names. Nothing of a mail |
| Names a meeting listens for | `MeetingController+Names.swift` | Nothing |

## Rules

- The daily finder shows at most 12 new rows a day. What was refused, is known or waits already takes no place among them (`PersonalStore.standing`). It calls a word a mistake only after two hearings and from the likeness of `FixRule.alike` on; New Word is the other answer in the row, and Add All leaves out whatever looks like an entry (`PersonalStore.isClear`).
- The people of the running meeting and of the last one (four hours) are listened for in dictations: `MeetingController.peopleNearby`, between the names on screen and those of the project. Worked out when asked for, saved nowhere, no guessed or forgotten names.
- Whatever finds a word calls `store.personal.propose(...)`. There is one list. Only `addQuietly` adds without asking: a word of the present project that was said three times. It says so and can be taken out.
- A Never is remembered by `Proposal.key`, so it holds for every source.
- Whoever sees the owner change a text calls `store.personal.edited(from:to:heard:)`. Two times back to what was heard: a misheard form is taken out for good, and a word the sound had decided for is no longer listened for.
- `ProjectWords.apply` only runs in coding and AI apps. A name made of everyday words, or used as plain words in the project's own README, CLAUDE.md or commits, is only written when the sentence points at it ("the X class", "X dot swift", "open X", and with "the" only for endings like controller or handler: "look at the X controller"), or when the owner once wrote it in place of the words. Two names that sound the same: neither. Loosen this only with `PersonalReviewTests.ordinary` in hand, and add sentences there. A name the owner changes back is refused from then on.
- `ProjectReader` runs git with no way to a server (`protocol.allow=never`, `GIT_NO_LAZY_FETCH`), with the project's hooks, monitors and signature programs off, and writes nothing. Names stay in memory; the project chosen by hand is sealed. Only the folders added in Settings are in the preferences, like the one from 3.0. Places macOS asks about are only looked at when the owner added a folder in there.
- Nothing that grows with the history, the Directory or a project runs on the main thread. Only the spell checker does, a word at a time (`English.lookUp`), and nothing is counted before the paste.
- A snippet in a sentence is only filled in when "insert" is meant: not after "don't" or "you", and not when it is taken back in the same breath (`Snippets.isMeant`).
- A snippet that is the whole dictation skips the model and the fitting. The clipboard is filled in for the paste only: History keeps `{clipboard}`.
- What cleanup is told about the owner or a person must never come out: `AboutMe.leaks` throws such a result away.
- `Store.deleteTerms` is final. Screens use `removeTerms`, which can be undone.

## Learning from sent mail

Directory, menu, Learn from My Sent Mail. `MailFile` finds and streams (mbox, Apple Mail's folder, .eml, all of them inside a .zip), `MailMessage` reads one mail, `MailOwn` keeps what its sender typed, `MailMiner` counts. Words go through `VocabularyMiner`.

- The mail is in memory only, while it is read. Never write, log or cache any of it, and never put a `Proposal` with this source into the list: 4.0 cannot read that and would show no proposals at all.
- Only mail from the addresses the owner ticked. Answers while away, invitations, newsletters and texts sent four times are left out, and so are quotes, signatures and files.
- `MailPrivate.open` leaves out sentences about passwords, numbers, addresses, health and money, and their neighbours. In doubt a sentence is private. A word in a harmless sentence of its own cannot be told apart ("I brought the Vraylar with me"), so rare words that are nobody's company are not ticked, and the page asks the owner to look.
- `MailHabits.apply` lays out a dictated mail by rule, after cleanup, in mail only. It adds, drops and swaps no word, apart from pairs like "don't" and "do not". A greeting or sign-off nobody said is never added. A mail laid out wrongly is worse than one left alone: when a name or an explanation follows the greeting (`Greeting.isUnsure`), when a sign-off has no name, when a text is not in the language the habits were counted in, or when fewer than 8 in 10 mails do it one way, the rule does nothing. Off, or with cleanup off, the text is as before.
- Everything can be taken out in one step: the entries, their uses and the row leave the disk at once, nobody counts as declined, and what was removed is only in memory for Undo until the window closes (`MailUndo`). Backups made before still hold it, sealed, until they rotate out. Entries the owner changed since stay. A second reading adds to the first and replaces only the habits it found.

Measured on three made-up people with a mailbox of 150 mails each and traps (`MailSample.swift`): `--selftest --bench mail --step names|style --split tuning|final`. Nora is for tuning, Anselm and Jo are final: how their names are heard and how their mails come out was measured with the finished rules, and once more after a review had changed them for other reasons (the first numbers had 7 of 16 mails ready; since then it is 8, also after a second review made the rules more careful). The filters for private words and the limit for a tick were adjusted while looking at the lists of all three. Debug build, 28 December 2026.

| Final | Without | Learned | Difference, 95% |
| --- | --- | --- | --- |
| Names and words written wrong (72 sentences, 3 synthetic voices) | 86.7% | 53.3% | 23 to 44 points fewer |
| The same with somebody else's mail | 86.7% | 86.7% | none |
| Ordinary words wrong | 1.88% | 1.88% | none |
| Mails not ready to send (16), by rule | 93.8% | 50.0% | 19 to 69 points fewer |
| Letters to change in them, by rule | 8.3% | 4.2% | 3 to 5 points fewer |
| Lines as wishes to the model, ready | 93.8% | 93.8% | none |
| Three of their own sentences as examples, ready | 93.8% | 100% | could be chance |

- Own sentences as examples helped nothing and would have kept lines of mail, so they are not in the app. Lines as wishes did little. The rules cost no words, and no model runs for them.
- Private words: before the first look at the results 2 of 15 planted ones came through, both medicines known by a brand name. A list of such names was added, so the 0 of 15 since then is no proof. Of 3 more in harmless sentences, planted afterwards, 2 were shown. They were ticked at first; the limit for rare words was raised after that.
- The parser was tried on 1,062 public mails (four lists of the Apache Software Foundation, March 2024): every one had a sender, a date and a text, none with broken letters or a quote left. 2 GB, nearly all of it attached files, took 11 s in a Debug build with 182 MB of memory.
- Never tried: a real Takeout or Apple Mail export, and the owner's own mail.

## Measuring

`--selftest --bench personal --split tuning|final` speaks made-up project sentences and meeting lines with macOS voices and compares no project, the right one and the wrong one. `--bench about` compares cleanup with and without About me. The sample is in `PersonalSample.swift`: do not tune on `final`.
