# What is to do

The list behind Yours to do on Home and the To do tab of a person's page. Switch: `notes.todo` (off is 4.0 exactly).

## Where things are

| File | What it holds |
| --- | --- |
| `Sotto/Core/Todo.swift` | A saved row (`Todo`), a line of the list (`TodoItem`), the sorting into open, maybe, older and done (`TodoLists`), and when two rows are one thing (`Todo.isSame`) |
| `Sotto/Core/TodoStore.swift` | The sealed table `todo`, and `todo_start`: when the list was first made |
| `Sotto/Core/TaskTalk.swift` | What somebody said that may be a task, as a piece of the sentence |
| `Sotto/Core/TaskDay.swift` | By when, from the words and the day of the meeting |
| `Sotto/Services/TodoFinder.swift` | Reads the meetings (`TodoFinder`) and brings the rows up to date (`TodoSync`) |
| `Sotto/Services/TodoList.swift` | What screens use: the lists, and what the owner can do |
| `Sotto/UI/PersonTasks.swift` | The To do tab, the field, the menu, the Undo bar |

## Rules

- **Certain** is what the owner added, what they typed, changed or kept in the notes, and a task of the notes, whichever model wrote it, that `TodoFinder.backing` finds in the transcript with `NotesWriter.check`: promised, or given by name and not refused, and not done on the spot. Everything else is a maybe, and a maybe is in no count.
- A maybe from speech is shown by leaving words away. No word is added.
- A day is shown only when one was said and it can mean one day. "Next Friday", or "Friday" said on a Friday, is none. In a maybe from the notes the day also has to be in the transcript.
- One row is saved per place. Two rows are one line of the list when they say the same with the same names, numbers and day. In doubt they stay two.
- A row that was certain is never deleted by Sotto. When new notes do not have it and the owner never touched it, it moves to Older and says so (under Maybe when it was also heard). It leaves the list altogether when the same task is now listed for somebody else, when the owner took its line out of the notes, or with its meeting.
- What the owner decided (`answer`, `isKept`, `later`) stays on the row. `TodoSync` finds the row again by the line of the notes, by the words, by the transcript lines it rests on. "Email the contract to Ana by Friday" is the "send Ana the contract" that was ticked when only the verb differs and both come from the same lines; "order the nails" is never "order the paint". Ticks are also kept in `Meeting.Details.done`, where 4.0 reads and writes them, and the meeting's side wins.
- Not a Task and Not Mine change the list only, never the notes.
- Older: no day and more than 30 days old, or more than 30 days late. Never what the owner typed or said yes to. On the first start also every maybe from more than 14 days before it (newer ones start under Maybe), except a task of the notes for a day that is not long past: that one stays in the list (`isFromBefore`), as 4.0 had it.
- In the owner's own field any single weekday counts ("on Friday", "Friday"), and today when it is that day (`TaskDay.typed`). In a meeting a day has to be the task's own.
- The list reads the meetings again only when a finished one, a name or the switch changed: lines of a running call wake nobody. Comparing goes on beside the main thread.

## How good it is (`--selftest --bench todo`)

AMI meetings with human-marked tasks (CC BY 4.0) and the made-up calls of the notes bench. Human transcripts, no recognition mistakes. "The owner" is the one with the microphone; everybody in a meeting was the owner once where more rows were needed. Read by one person who built it.

| What was said, 142 meetings | 4.0 | 4.1 |
| --- | --- | --- |
| lines in the list, for the owner | 252 open tasks | 0 open tasks, 26 maybes |
| in one meeting, at most | 10 | 2 |
| real, by reading | about 15 of 60 | 39 of 69 (everybody's) |

| Notes of the small model, not checked | tasks | certain | certain ones that are right |
| --- | --- | --- | --- |
| ten made-up calls | 37 | 23 | 23 of 23 |
| 27 AMI meetings the rule was tuned on | 153 | 8 | 7 of 8 |
| 13 AMI meetings no rule had seen | 97 | 4 | 3 of 4 |

- Together 33 of 35 right, 10 of 12 on real meetings: few, because those meetings are designers talking about a made-up product. The untouched set alone is too small to say 9 of 10, and one of its three is a close call ("I put all the minutes I make into the shared folder").
- Before `TaskTalk.isTakenOn`, `NotesWriter.check` alone let 27 of the 153 through, and about 16 of them were right.
- Of 86 human-marked tasks in the 40 AMI meetings, 5 have a certain item and 56 at least a maybe. 14 of the 37 tasks of the made-up calls are only a maybe.
- For the owner, per meeting (40 AMI meetings): 4.0 showed about 2.3 open items, 4.1 shows 0.05, and about 0.6 maybes.
- Notes by the large model pass the same test since 4.2: 5 of its 9 tasks on 11 AMI meetings are certain, all 5 right (`docs/notes-evaluation.md`).
