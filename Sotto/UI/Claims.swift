import Foundation

/// What the What's New page says about a switch beyond its title and line.
struct Claim {
    /// The number, with how it was measured in a few plain words. Nil: there
    /// is none worth showing, and the row shows none.
    var measured: String?
    /// Where that number stands, so that it can be checked again: a page
    /// under `docs/`. Never shown. A claim without one is not shown either.
    var source: String = ""
    /// One line that works when done exactly as written.
    var howToTry: String?
    /// Where Try It goes. See `Feature.opens`.
    var opens: String?
    /// Checked on made-up fields and texts only, never seen working in a real app.
    var untried = false
}

/// Every number on the What's New page, in one place, each with its source.
///
/// The rules for this table:
/// - A number is the one its lane's report or doc gives for the code as it
///   is now. When a report changes, change it here, nowhere else.
/// - It says how it was measured: how many, of what, and against what.
/// - A number from the set something was tuned on is not shown when there is
///   one from a set that was kept aside.
/// - The page shows a number only from here. `Feature.measured` in a lane's
///   file shows only when the entry below passes it on by name.
/// - A sentence in quotes that a rule handles is listed in `examples`, and
///   the self test says it to the rule (`ScreensTests.claims`).
/// - "Never" and "always" only where `promises` names the check that holds it.
@MainActor
enum Claims {
    /// What the page says where a switch has never been seen working in a real app.
    static let untried = "Untested in real apps"

    /// All of 4.0 against 3.0, from the sound to the inserted text. Stands at the top of the page.
    static let whole = Claim(
        measured: "Ready to send without a touch: 26% to 59% of 481 test dictations. Most of that is the space, the capital and the period where the text goes in.",
        source: "docs/numbers.md, All of it together: the final run on cc8a7b6, 481 dictations nobody tuned on: ready 26% to 59%, the text alone 57% to 63%, content words lost 5.2% to 4.3%, heard right and then made wrong 14 to 5 of 469. Meaning changed 35% to 33% could be chance and is not claimed")

    static let all: [String: Claim] = [
        // MARK: Captions
        "captions.meeting": Claim(
            measured: "A word shows 0.7 seconds after it is said, nine of ten within 1.5 (8 public meetings kept aside, 3 minutes of each). 3 of 100 words change after they showed.",
            source: "docs/captions.md, Measured: test split, 0.71 s and 1.53 s, 2.8%",
            howToTry: "Start a meeting. The captions open at the bottom of the screen.", untried: true),

        // MARK: Hearing
        "hearing.ultra": Claim(
            measured: "All of hearing together: words wrong 9.1% to 7.5% (319 clips kept aside for this number, more than chance). The model alone: commands and numbers right 33% to 60%.",
            source: "docs/numbers.md, Hearing: 7.5% (1.80 points better, 0.88 to 2.75); the speech model alone 59.8%",
            howToTry: "Dictate as usual. Settings, Cleanup says which speech model is at work.", opens: "settings:speech"),
        "hearing.spokenForms": Claim(
            measured: "Commands, addresses and numbers written as typed: 60% to 68% on top of the better model (164 of them in 35 clips kept aside).",
            source: "docs/numbers.md, Hearing: the speech model alone 59.8%, all of 4.0 68.3%",
            howToTry: "In a terminal, say \u{201C}git status double dash short\u{201D}."),
        "hearing.names": Claim(
            measured: "Directory words right: 62 to 94 of 129 (clips kept aside). Put where nobody said them: 8 to 0.",
            source: "docs/numbers.md, Hearing"),
        "hearing.nameQuestions": Claim(
            measured: "Directory words right: 94 to 100 of 129. About one dictation in eleven waits 0.2 seconds for it.",
            source: "docs/numbers.md, Hearing; questions: one in eleven, 211 ms"),
        "hearing.shortStretches": Claim(
            measured: "Words wrong at a table microphone: 26.0% to 20.9% (four public test meetings, 8 minutes of each).",
            source: "docs/dictation-evaluation.md, Meetings cut in shorter stretches"),
        "hearing.early": Claim(
            measured: "Long dictations: 118 ms left to do when you stop, was 230, and the same text in 55 of 55 clips.",
            source: "docs/numbers.md, Hearing"),
        "hearing.lastWord": Claim(
            measured: "Last word lost 14 times instead of 9 in 170 clips whose key came up a little early, which can be chance.",
            source: "docs/dictation-evaluation.md, A shorter wait after the key is released",
            howToTry: "Switch it on and dictate a few short sentences. Look whether a last word is missing."),

        // MARK: Cleanup
        "cleanup.prompt": Claim(
            measured: "All of cleanup together, in Tidy: ready to send 73% to 85% of 81 made-up dictations kept aside (more than chance).",
            source: "docs/numbers.md, Cleanup: Tidy, ready 73% to 85%, p 0.02",
            howToTry: "Say a sentence with a slip in it: \u{201C}meet at three, no, at four\u{201D}."),
        "cleanup.guard": Claim(
            measured: "All of cleanup together, in Tidy: meaning kept in 91% to 96% of 81 made-up dictations kept aside, which can be chance, and in 64% to 82% of 297 public questions with slips of the tongue.",
            source: "docs/numbers.md, Cleanup: no harm 91% to 96% (p 0.22), Disfl-QA 64% to 82%"),
        "cleanup.early": Claim(
            measured: "From the heard text to the cleaned one, in Tidy: 40 words in 0.52 s, was 0.71. 150 words in 0.63 s, was 1.95 (3 to 8 made-up texts per length, one round).",
            source: "docs/numbers.md, Cleanup: Tidy, Release, 4.0 as in the app"),
        "cleanup.pieces": Claim(
            measured: "Two test dictations of 1,500 and 4,000 words: 3.0 gave up and delivered every um, 4.0 cleans them.",
            source: "docs/numbers.md, Cleanup"),

        // MARK: At the cursor
        "cursor.fit": Claim(
            measured: "Texts that fit their place: all of 103, was 53 (the table its rules were written with, so a check and no estimate for daily use).",
            source: "docs/numbers.md, At the cursor: about half of the table, all of 103. The whole-way number without it was measured on older code and is not shown. Seen in real apps: the field lab passed on this Mac and the owner used it for a day",
            howToTry: "Put the cursor in the middle of a sentence in a note or a mail and dictate three words."),
        "cursor.landing": Claim(
            source: "The field lab (real Accessibility, a real paste into a hidden window) passed on this Mac, and the owner used it for a day",
            howToTry: "Copy a link, dictate into a note, then press Command-V: the link is pasted."),
        "cursor.learn": Claim(
            source: "docs/numbers.md, At the cursor: no real Accessibility reading seen working",
            howToTry: "Dictate into a note or a mail (not a terminal), fix a name right there, and click somewhere else. It is listed in the Directory, under Review.",
            untried: true),
        "cursor.names": Claim(
            measured: "Names on screen heard right: 21 to 42 of 60, and no ordinary word changed in 426 (synthetic voices, names handed over by the test, against 4.0 without it). Reading a real window: not tried yet.",
            source: "docs/numbers.md, At the cursor: 21 of 60, 42 of 60; CursorFeatures.swift"),
        "cursor.swap": Claim(source: "docs/numbers.md, At the cursor", untried: true),
        "cursor.sendWords": Claim(
            measured: "Found 8 of 8, sent by mistake 0 of 18 (made-up texts, not speech).",
            source: "docs/numbers.md, At the cursor",
            howToTry: "Pick the apps under Settings, Dictation, Pasting. Then end a message there with a pause and \u{201C}send it\u{201D}.", opens: "settings:cursor"),

        // MARK: Personal
        "personal.project": Claim(
            measured: "Project names written wrong: 74% to 57% (72 sentences in synthetic voices, against 4.0 without it). Unusual names: 88% to 38%.",
            source: "docs/numbers.md, Personal: 73.6% to 56.9%, unusual words 87.5% to 37.5%",
            howToTry: Feature.projectWords.howToTry),
        "personal.meetingNames": Claim(
            measured: "Attendee names written wrong: 96% to 76% (36 lines in synthetic voices, against 4.0 without it).",
            source: "docs/numbers.md, Personal: 95.6% to 75.6%"),
        "personal.mail": Claim(
            measured: "Names from sent mail written wrong: 87% to 53% (72 made-up sentences in synthetic voices, two made-up mailboxes kept aside). Ordinary words: no change.",
            source: "docs/personal.md, Learning from sent mail: 86.7% to 53.3%",
            howToTry: "Open Directory, then More at the top, Learn from My Sent Mail.", opens: "dictionary"),
        "personal.mailStyle": Claim(
            measured: "Dictated mails ready to send: 1 to 8 of 16 (made-up mails of two made-up people kept aside).",
            source: "docs/personal.md, Learning from sent mail: not ready 93.8% to 50%",
            howToTry: "Learn from your sent mail first, then dictate a mail with a greeting and a sign-off.", opens: "dictionary"),
        "personal.about": Claim(
            measured: "Wishes about style not followed: 88% to 44% (16 texts). Words lost: 0% to 4% (22 texts), which could be chance.",
            source: "docs/numbers.md, Personal",
            howToTry: "Switch it on, open Directory, About Me, write two lines, then dictate.", opens: "dictionary"),
        "personal.notes": Claim(
            howToTry: "Switch it on, write a note on a person in the Directory, then dictate a sentence about them."),

        // MARK: Meetings and notes
        "notes.checked": Claim(
            measured: "With the bigger model: 16 of 20 lines right, was 8, and 9 of 10 tasks right, was 1. Far fewer lines: 12 tasks where 3.0 wrote 66 (12 public test meetings, marked by hand). With the small model no better.",
            source: "docs/notes-evaluation.md, Twelve AMI test meetings",
            howToTry: "Gemma 4 26B writes the notes now, or as soon as there is room. Record a meeting, or open one and choose Write Again.", opens: "settings:notesModel"),
        "notes.whole": Claim(
            measured: "Tasks with the right date: 6 of 9, was 0, and none wrong (5 made-up calls, measured with checked notes, which date them the same way).",
            source: "docs/notes-evaluation.md, After the third review", opens: "meetings"),

        // MARK: While dictating
        "pill.liveWords": Claim(
            measured: "No slower in the test: the text came 61 ms after the release without the words, 58 ms with them (10 runs, one synthetic voice).",
            source: "docs/numbers.md, While dictating",
            howToTry: "Talk for five seconds and look above the pill."),
        "pill.controls": Claim(howToTry: "Point at the pill while you dictate."),
        "pill.micOrder": Claim(howToTry: "Switch it on and put your microphones in order.", opens: "settings:micOrder"),
        "pill.editByVoice": Claim(howToTry: "Switch it on, select a sentence, hold the dictation keys and say \u{201C}make it shorter\u{201D}."),
        "pill.quickNote": Claim(howToTry: "Switch it on and press Control-Option-N. Hold the dictation keys and talk into the note."),

        // MARK: Screens. Tests and Which is better keep their numbers next to their rule.
        "screens.trials": Claim(measured: Feature.trials.measured, source: "ScreensFeatures.swift, from the made-up trials in ScreensTests.chance"),
        "screens.blind": Claim(measured: Feature.blindChoice.measured, source: "ScreensFeatures.swift, from the made-up sittings in ScreensTests.chance"),
        "screens.home": Claim(
            measured: "Things to act on without scrolling in the smallest window: 7, was 0.", source: "docs/numbers.md, Screens, row 5"),
        "screens.history": Claim(
            measured: "Copy the last dictation: 1 key after opening, was 2 clicks.", source: "docs/numbers.md, Screens, row 6"),
        "screens.settings": Claim(
            measured: "The longest group is 637 points tall, the one page was 2,622. Help for the 3.0 settings: 118 words, was 508.",
            source: "docs/numbers.md, Screens, row 7"),
        "screens.keys": Claim(measured: "11 keys in the menu bar, was one hidden key.", source: "docs/numbers.md, Screens, row 9"),
        "screens.colors": Claim(
            measured: "Faintest text in Sotto\u{2019}s own colours 4.9 to 1 against its background, was 1.9 to 1 (read from pictures of the screens, 4.5 is the bar).",
            source: "docs/numbers.md, Screens, row 10"),
    ]

    /// A sentence in quotes on the page that a rule turns into something, as the owner would say it.
    struct Example {
        enum Rule { case symbols, project }
        var feature: String
        var rule: Rule
        var said: String
        var wanted: String
    }

    static let examples: [Example] = [
        .init(feature: "hearing.spokenForms", rule: .symbols, said: "git status double dash short", wanted: "git status --short"),
        .init(feature: "hearing.spokenForms", rule: .symbols, said: "run it with double dash help", wanted: "run it with --help"),
        .init(feature: "hearing.spokenForms", rule: .symbols, said: "open index dot ts", wanted: "open index.ts"),
        .init(feature: "hearing.spokenForms", rule: .symbols, said: "first buy milk new line then call the bank", wanted: "first buy milk\nThen call the bank"),
        .init(feature: "personal.project", rule: .project, said: "open dictation controller", wanted: "open DictationController"),
        .init(feature: "personal.project", rule: .project, said: "open the dictation controller", wanted: "open the DictationController"),
        .init(feature: "personal.project", rule: .project, said: "open index dot ts", wanted: "open index.ts"),
        .init(feature: "personal.project", rule: .project, said: "the last word class is too long", wanted: "the LastWord class is too long"),
    ]

    /// Where a title or a line says "never" or "always", and the check that holds it.
    static let promises: [String: String] = [
        "cursor.context": "CursorTests: next to a password nothing is read",
        "notes.background": "NotesTests: what the calendar says is never a source",
        "personal.learning": "\u{201C}Never\u{201D} is the name of the button in the Directory",
        "pill.endings": "Says what 3.0 did",
    ]

    /// The quoted sentences of a text.
    static func quoted(_ text: String) -> [String] {
        var found: [String] = []
        var rest = text[...]
        while let open = rest.firstIndex(where: { $0 == "\u{201C}" || $0 == "\"" }) {
            let after = rest[rest.index(after: open)...]
            guard let close = after.firstIndex(where: { $0 == "\u{201D}" || $0 == "\"" }) else { break }
            found.append(String(after[..<close]))
            rest = after[after.index(after: close)...]
        }
        return found
    }

    static func saysNeverOrAlways(_ text: String) -> Bool {
        text.lowercased().split(whereSeparator: { !$0.isLetter }).contains { $0 == "never" || $0 == "always" }
    }

    /// Titles, lines and numbers that promise never or always without a check named for it.
    static var loosePromises: [String] {
        var loose = Feature.all.filter { saysNeverOrAlways($0.title + " " + $0.line) && promises[$0.id] == nil }.map(\.id)
        loose += all.filter { saysNeverOrAlways(($0.value.measured ?? "") + " " + ($0.value.howToTry ?? "")) }.map { $0.key + " (Claims)" }
        if saysNeverOrAlways(Review.intro + " " + Review.changesIntro) { loose.append("the page itself") }
        loose += Review.changes.filter { saysNeverOrAlways($0.title + " " + $0.line + " " + $0.how) }.map { $0.title + " (4.2)" }
        return loose.sorted()
    }
}
