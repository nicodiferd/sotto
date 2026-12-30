# Where things go in 0.4

For whoever adds something new. Each lane has files of its own, so that lanes can land at the same time. Rule for all of it: with every feature off, a dictation comes out exactly as in 0.3.0 (apart from two fixes: the original stays the original, and the last dictation never blocks the next).

| You add | It goes in |
| --- | --- |
| A switch | `Sotto/Features/<Lane>Features.swift`: a `static let` and an entry in the list. `howToTry:` is one line for the owner that works when done exactly as written, `opens:` is where Try It goes (`"history"`, `"settings:keep"`). Both show on the What's New page |
| A number on What's New | `Sotto/UI/Claims.swift`, the one place for them: the number as its page gives it now, how it was measured in a few plain words, and the page under `docs/` it stands in (`docs/numbers.md` has the ones without a page of their own). Not from the set it was tuned on when there is one from a set kept aside. A sentence in quotes that a rule handles goes into `Claims.examples`, "never" and "always" need the check that holds them in `Claims.promises` |
| A trial of two ways | `Trial.all` in `ScreensFeatures.swift`. For a switch: `Trial.of(.yourFeature, id:, title:, unit:, notice:)`. By `.day` for what is seen or heard. A trial never writes a setting: code asks `Trial.yours.side(settings, sides)`, with the sides in `DictationContext.sides` or from `trials.sides(of: id)`. Say in `idle` when both ways are the same, and in `counts` which dictations they can differ for |
| A setting | A `SettingKey` next to the code that uses it. `AppSettings.swift` stays as it is |
| Settings on screen | A file in `Sotto/UI/Settings`, and one line in `SettingsView.sections` under its group. `.settingsRow("name")` on a row plus an entry in `SettingsEntry.all` lets search and links (`navigation.open("settings:name")`) find it. Help is one short sentence, the rest goes behind `MoreHelp` |
| A step of a dictation | `Sotto/Dictation/<Name>Step.swift` |
| Something read from the app in front | A `ContextReader.Source`, listed in `ContextReader.sources` |
| A number per dictation | An optional field in `DictationRun` |
| Checks | `Sotto/App/<Lane>Tests.swift` |
| A benchmark | Your own file on top of `Bench` (`Sotto/App/Bench.swift`) |
| Practice data | `PracticeData.fill` in `Practice.swift` |

## A dictation, step by step

`DictationController` owns the microphone and a line of finished recordings. It works on them one at a time, in the order they were spoken, and saves in between. What happens to one is `DictationChain`: a `Draft` goes through

`hear` → *(original saved)* → `sendWords` → `spokenForms` → `directory` → `cleanup` → *(text saved)* → `fit` → `deliver` → `watch`

- Each step is `run(draft, tools) async -> Draft`. It fills its own field (`heard` and `swapped`, `spoken`, `fixed`, `cleaned`, `inserted`) and reads `draft.text`, the best text so far. It never throws and never touches an earlier field: a step that fails returns the draft it got.
- `draft.text` is what History saves. `draft.inserted` is only pasted.
- `fit` and `deliver` run only when the text is delivered: not for Transcribe Again, after a crash, or after Escape. Polish Again runs `spokenForms`, `directory` and `cleanup`.
- `watch` runs on the side with the samples taken out. It may take a minute; several can run at once, and the numbers it changes are saved when it returns.
- After the release, Escape means something only while `Feature.pillEscapeStops` is on. It cancels the `cleanup` task. Anything slow in there has to notice cancellation. Other steps ask `tools.isStopped()`.
- Steps are timed by themselves (`run.ms`).
- Cleanup takes a `CleanupRequest` (text, glossary, style, context, examples) and returns the text or a `CleanupRefusal`. Of `context` the prompt gets only names from the screen, as spellings. `examples` are past corrections that `CleanupHabits.usable` lets through.

## Context

`ContextReader.start()` runs at key down. The app's name, id and kind are there at once. A source runs on a thread of its own, may block, and calls `reading.update { $0.windowTitle = ... }`. Whoever wants the context waits at most until 0.3 s after key down (`ContextReading.budget`); what comes later is not in the draft. A source checks its own switch before anything else, returns at once when `Practice.isOn`, and skips secure fields. Nothing of it goes to disk, to a log, or into `DictationRun`.

What the cursor lane fills in (`ContextReader.window`, switch `cursor.context`):

- `field` (`FieldKind`), `before`, `selection`, `after`: the text field, read again just before the paste. Nil means that nobody knows, which is not the same as empty.
- `windowTitle`, `document` (path or address), `processID`.
- `names`: at most 40 names and unusual words, those near the cursor first. The only thing from the screen that may go to a model or to the dictionary boosting, for this one dictation.
- All of it is dropped by `context.forgetScreen()` when the text is delivered, so `watch` does not have it.
- Read something else from another app with `FieldReader` and `FieldNode`, off the main thread (`ContextReader.offMain`), and only after `ContextReader.mayRead`.

After the paste `draft.landed` says how it ended (`Landing`) and in which field (in memory). Never press a key or touch the clipboard except through `OutputService.land`.

A pasted text is changed in one way only, `LastPaste`: `swap` (what was said, and back), `replace` (a fixed text) and `takeOut` (undo). Each finds exactly the text Sotto put there, selects it and pastes over it, or touches nothing. Never press Command-Z. All of them mark the dictation, so the watcher learns nothing from Sotto's own change; whoever takes a correction from the owner directly calls `LastPaste.settle(id)`, so that it counts once.

A text that replaces a selection sets `draft.over` (built from `context.selected`): `land` looks once more right before the keystroke and pastes only when the same text is still selected in the same field. `draft.isEdit` says that what was said is an instruction and no other version of the text.

Words the owner corrected in the app itself are `store.fixes` (`WordFix`): `waitingFixes` are proposals to show, with `accept`, `decline` and `undo`. `store.note(changes)` adds to them.

## Settings

```swift
extension SettingKey where Value == Double {
    static let longPause = SettingKey("hearing.longPause", 0.8)
}
settings[.longPause] = 1.2
Slider(value: settings.binding(.longPause), in: 0.4...2)
```

Any `Codable` works. Names start with the lane and are never reused. `settings.reset(key)` goes back to the default. Settings are read on the main thread: hand a value to an actor instead of reading it there.

## Numbers

`DictationRun` is sealed in the table `dictation_side`, goes away with its dictation, and is in backups. Fields are optional, choices are plain strings, and there are never words in it. `store.updateRun(id) { ... }` changes it, `store.runs[id]` reads it. 0.3.0 opens the same database: do not change the tables it knows. Something new that is stored gets a table of its own, sealed, made with `addTables` from a schema listed in `Store.newSchemas` (so that nothing is added to an older history before its copy is written, `StoreUpgrade.swift`), added to `Store.deleteAll`, with a trigger like `dictation_side_gone` when it belongs to a dictation.

## Nothing lost

- `Store.update` returns whether it was saved. The last write of a dictation carries the whole text and only then makes it done, and only done dictations lose their audio.
- Transcribe Again leaves the row alone until the new text is complete. Escape, an error or silence change nothing.
- What the owner has to be told about a dictation that did not arrive goes through `warn`, not `flash`: it waits until nothing else is on screen.
- What a table of ours says about a text that 0.3.0 can change is tied to that text: swapped words are sealed with the original, `MeetingSide.shownAs` is a digest of the notes. When they no longer fit, the text 0.3.0 wrote counts.
- To try a real older version: put `scripts/old-version/OldVersion.swift` into `Sotto/App` of a worktree at its tag, call `OldVersion.visit` at the top of its `SelfTest.run` when `--visit <folder>` is given, build it there, and run the three commands in `Sotto/App/OldVersionCheck.swift`. For 4.1, `OldFourOne.swift` goes in as well, and its `visit` is called after `OldVersion.visit` with the same folder: it reads what only 4.2 knows, makes more backups than stay, reads 4.2's settings and deletes everything on a copy. From 4.0 on the controller says `isBusy` itself, not its phase. A version up to 4.0 puts an icon into the menu bar: give its app a `Settings` scene instead of the `MenuBarExtra` first. Do this again when a table or a sealed field changes. The to-do list has steps of its own, `todo-write` and `todo-check`, with `scripts/old-version/OldTodo.swift` in a worktree of 4.0 in between (bring `Main` from `SottoApp.swift` along, or the old build puts an icon into the menu bar).

## Checks

- `scripts/selftest.sh` runs every section at the same time in processes of their own; it has to pass before anything lands. `Sotto --selftest --only hearing` runs one, `--selftest --list-sections` lists them, plain `--selftest` runs all in one process.
- A section needs nothing from another and puts back what it changed: the plain run shares one store and one set of settings.
- Sections run next to each other on a busy Mac. Check the order of things, not that something took under 100 ms.
- `DictationTests.Desk` is a dictation without a microphone, a model or a real paste: replace steps with `desk.controller.chain.steps[.hear] = ...`, press with `hotkeyDown()` and `hotkeyUp()`, look at `desk.pasted`. The outlet is shared, so make one desk at a time and put `OutputService.outlet` back.

## Benchmarks

Write a manifest (`[Bench.Clip]` as JSON) to `~/Library/Caches/sotto-eval/<name>/`, then:

```swift
let clips = try Bench.clips(manifest, split: "tuning")
await Bench.run("spoken-forms", clips: clips, variants: [
    .init(name: "3.0") { $0.given ?? "" },
    .init(name: "forms-1") { SpokenForms.apply($0.given ?? "") },
]) { clip, output in ["clips": .init(wrong: output == clip.wanted ? 0 : 1, of: 1)] }
```

Outputs are cached per clip under the variant's name, so a changed variant needs a new name. The first variant is what the others are compared with; "could be chance" means that the 95% interval contains zero. Start it from your own flag in `SelfTest.run`, next to `--ask-bench`. Times count only from a Release build.

## One example: "new line" becomes a line break

1. `HearingFeatures.swift`:

   ```swift
   static let spokenLineBreaks = Feature(
       id: "hearing.lineBreaks", title: "Say \"new line\"", line: "Starts a new line where you say so.", group: .hearing)
   static let hearingFeatures = [spokenLineBreaks]
   ```

2. `SpokenFormsStep.swift`:

   ```swift
   static func run(_ draft: Draft, _ tools: DictationTools) async -> Draft {
       guard tools.settings.isOn(.spokenLineBreaks) else { return draft }
       var draft = draft
       draft.spoken = SpokenForms.apply(draft.text)
       return draft
   }
   ```

3. `HearingTests.swift`: that it works, that "a new line of coats" stays, and that nothing changes while it is off.
4. Nothing else. The switch shows up wherever `Feature.all` is listed (with `settings.verdict(feature)` for keep or drop), its id is saved with each dictation, and the original text still says "new line".
