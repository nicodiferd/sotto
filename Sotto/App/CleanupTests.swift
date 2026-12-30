import Foundation

/// `--selftest --only cleanup`. Needs nothing from other sections, and no model: the guard, the pieces, what is
/// skipped and what is taken back, above all what must not happen.
@MainActor
enum CleanupTests {
    /// So that a check can be written with or without a detail.
    @MainActor
    struct Checker {
        var report: SafetyTests.Check
        func callAsFunction(_ name: String, _ passed: Bool, _ detail: String = "") { report(name, passed, detail) }
    }

    static func run(_ model: AppModel, check report: @escaping SafetyTests.Check) async {
        let check = Checker(report: report)
        guardChecks(check)
        pieceChecks(check)
        cleanChecks(check)
        takenBackChecks(check)
        reviewChecks(check)
        habitChecks(check)
        brokenChecks(check)
        sampleChecks(check)
        await CleanupStepTests.run(model, check)
        await CleanupMeaningTests.run(model, check)
    }

    private static func guardChecks(_ check: Checker) {
        func reasons(_ said: String, _ cleaned: String, _ terms: [String] = []) -> [CleanupGuard.Reason] {
            CleanupGuard.check(cleaned, said: said, terms: terms).findings.map(\.reason)
        }
        func refuses(_ name: String, _ said: String, _ cleaned: String, _ reason: CleanupGuard.Reason, _ terms: [String] = []) {
            let result = CleanupGuard.check(cleaned, said: said, terms: terms)
            check("guard refuses \(name)", result.findings.contains { $0.reason == reason } && result.text != cleaned, "\(result.findings) \(result.text)")
        }
        func accepts(_ name: String, _ said: String, _ cleaned: String, _ terms: [String] = []) {
            let result = CleanupGuard.check(cleaned, said: said, terms: terms)
            check("guard accepts \(name)", result.findings.isEmpty && result.text == cleaned, "\(result.findings)")
        }
        refuses("another number", "we need fifteen chairs", "We need 50 chairs.", .number)
        refuses("a lost number", "ship it on the third of June", "Ship it in June.", .number)
        refuses("a lost not", "I do not want this to go out", "I do want this to go out.", .negation)
        refuses("a new not", "we can ship it today", "We can not ship it today.", .negation)
        refuses("a lost name", "ask Marta about the lease today", "Ask about the lease today.", .name)
        refuses("a statement turned into a question", "The door is locked at night.", "Is the door locked at night?", .question)
        refuses("a word nobody said", "send the file to the printer", "Send the updated file to the printer.", .added)
        refuses("a name from the screen nobody said", "I'll look at it tonight", "I'll look at it tonight, Priyanka.", .name, ["Priyanka"])
        refuses("softened swearing", "this fucking build is slow", "This freaking build is slow.", .swearing)
        let long = "The roof is new. " + (1...30).map { "word\(["a", "b", "c", "d", "e", "f"][$0 % 6])\($0)x" }.joined(separator: " ") + ". The door is old."
        refuses("a lost passage", long, "The roof is new. The door is old.", .passage)

        accepts("numbers written as digits", "it costs two hundred and forty euros at quarter past six", "It costs 240 euros at 6:15.")
        accepts("a correction with a cue", "let's meet on Tuesday, no wait, Thursday at five, I mean six", "Let's meet on Thursday at 6.")
        accepts("a correction without a cue", "the meeting is in the kitchen in the big hall", "The meeting is in the big hall.")
        refuses("a number gone without a cue", "the meeting starts at nine at ten", "The meeting starts at 10.", .number)
        accepts("a Directory word for what sounded like it", "ask keddy if the graphana board is up", "Ask Kedi if the Grafana board is up.", ["Kedi (a person's name)", "Grafana"])
        accepts("short forms", "I cannot do it and I am going to say so", "I can't do it and I'm gonna say so.")
        accepts("fillers and words said twice", "um so the the thing is uh broken", "The thing is broken.")
        accepts("a list", "two chores, one, sweep the attic, two, oil the hinges", "Two chores:\n1. Sweep the attic\n2. Oil the hinges")
        accepts("a list with dashes", "shopping list first oat milk second coffee filters", "Shopping list:\n- Oat milk\n- Coffee filters")
        refuses("a number lost from the middle of a line", "we need second coats and three cans", "We need coats and cans.", .number)
        let mail = CleanupGuard.check("Hi Oskar,\n\nThe contract starts on Monday.\n\nBest,", said: "hi Oskar the contract starts on Monday")
        check("an invented sign-off goes without a trace", mail.text == "Hi Oskar,\n\nThe contract starts on Monday.", mail.text.debugDescription)
        let named = CleanupGuard.check("Thanks, Priyanka Rao. I'll look at it.", said: "Thanks, I'll look at it.", terms: ["Priyanka Rao"])
        check("a name that goes leaves no stray comma", !named.text.contains(",.") && !named.text.contains("Priyanka"), named.text)
        accepts("code written together", "rename it to fetch user", "Rename it to fetchUser.")

        let said = "We need fifteen chairs. Um, and, uh, the hall is open from nine. Bring the, the keys."
        let mixed = CleanupGuard.check("We need 50 chairs. The hall is open from 9. Bring the keys.", said: said)
        check("only the changed sentence falls back", mixed.text == "We need fifteen chairs. The hall is open from 9. Bring the keys." && mixed.restored + mixed.mended == 1, mixed.text)
        check("a sentence put back loses its um and a doubled word, nothing else",
            CleanupGuard.light("Um, so the, uh, the plan is that we, um, wait. He had had enough, no?") == "so the plan is that we wait. He had had enough, no?",
            CleanupGuard.light("Um, so the, uh, the plan is that we, um, wait. He had had enough, no?"))
        check("a word is put back without losing the rest of the edit",
            CleanupGuard.check("Send the updated file to the printer, since it's urgent.", said: "um send the the file to the printer because it's urgent").text
                == "Send the file to the printer, because it's urgent.")
        refuses("the half that was taken back", "we start at half past six, sorry, quarter to seven", "We start at 6:30.", .correction)
        refuses("the wrong person", "He said he would no wait she said she would handle it.", "He said he would handle it.", .correction)
        refuses("a double negative turned around", "Don't not call him, he'll be upset.", "Don't call him, he'll be upset.", .negation)
        refuses("a turned price", "It is three hundred and forty, not three fifty.", "It is $350, not $340.", .order)
        refuses("an instruction that was carried out", "Make this shorter. We are going to have to push the launch.", "We have to push the launch.", .passage)
        refuses("one missing swear word", "this shit is slow and the other shit is broken", "This is slow and the other shit is broken.", .swearing)
        refuses("a lost limit", "I'll be there around eight", "I'll be there at 8.", .limit)
        refuses("a lost condition", "call me unless it rains", "Call me, it rains.", .limit)
        refuses("somebody else", "when I change the language it breaks", "When you change the language, it breaks.", .person)
        for style in AppSettings.CleanupStyle.allCases {
            for (said, wrote) in [
                ("Put the button on the left on the right side of the header.", "Put the button on the left side of the header."),
                ("Send it to the design team the marketing team before lunch.", "Send it to the design team and the marketing team before lunch."),
                ("Use a dictionary use a set for this.", "Use a dictionary and a set for this."), ("Ask the plumber the painter about it.", "Ask the plumber or the painter about it."),
            ] {
                let result = CleanupGuard.check(wrote, said: said, style: style)
                check("\(style.rawValue) keeps both versions rather than the wrong one: \(wrote)", result.text == said, result.text)
            }
        }
        accepts("an and in a list with commas", "bring the red cup, the blue cup, the green cup", "Bring the red cup, the blue cup, and the green cup.")
        accepts("an and between two sentences", "we ate the soup we left the bread", "We ate the soup, and we left the bread.")
        refuses("the first of two versions kept", "put it on the left on the right side", "Put it on the left side.", .lost)
        accepts("sorry that is no correction", "Um, I'm sorry I can't make it", "I'm sorry I can't make it.")
        accepts("sure that is no answer", "Uh sure, I can do that", "Sure, I can do that.")
        accepts("a phone number in digits", "call five five five zero one four two today", "Call 555-0142 today.")
        accepts("a date in digits", "on the twenty first of June twenty twenty six", "On June 21, 2026.")
        accepts("an address in digits", "the server is one ninety two dot one sixty eight dot one dot twelve", "The server is 192.168.1.12.")
        accepts("money in digits", "it was twelve hundred and six dollars and forty cents", "It was $1,206.40.")
        accepts("a repeated swear word", "This damn thing. I mean this damn build is slow.", "This damn build is slow.")
        check("dashes and headings nobody dictated go",
            CleanupGuard.undressed("## Plan\n**We** wait \u{2014} then we go.", said: "plan we wait then we go") == "Plan\nWe wait, then we go.")
        check("bullets nobody dictated go", CleanupGuard.undressed("We need:\n- Tape\n- Glue", said: "we need tape and glue") == "We need: Tape Glue")
        check("a dictated list stays", CleanupGuard.undressed("Chores:\n1. Sweep\n2. Dust", said: "chores one sweep two dust") == "Chores:\n1. Sweep\n2. Dust")
        check("a protected form that is gone is put back",
            CleanupGuard.check("Run git status.", said: "run git status --short", protected: ["--short"]).text.contains("--short"))
        check("a reason for a lost number is a number", reasons("take four pills", "Take pills.") == [.number])
    }

    private static func pieceChecks(_ check: Checker) {
        let long = CleanupSample.joined(CleanupSample.tuning, words: 4_000, id: "long").raw
        let pieces = CleanupPieces.pieces(long, size: 120)
        check("pieces put together are the text", pieces.joined() == long && pieces.count > 20, "\(pieces.count)")
        check("no piece is much too long", pieces.allSatisfy { $0.wordCount < 400 }, "\(pieces.map(\.wordCount).max() ?? 0)")
        let half = String(long.prefix(long.count / 2))
        let early = CleanupPieces.pieces(half, size: 120)
        check("a text that grows keeps its pieces", early.count > 5 && Array(pieces.prefix(early.count - 1)) == Array(early.dropLast()))
        let forty = "The roof is dry again since the weekend, and nobody has been up there with the ladder since. We paint the fence on Monday when the sun is out and the wind is gone. Bring the brushes."
        check("forty words have an end of their own", CleanupPieces.pieces(forty, size: 60, first: 25).count == 2 && CleanupPieces.pieces(forty, size: 60).count == 1)
        let withFirst = CleanupPieces.pieces(long, size: 60, first: 25)
        check("a short first piece makes no more pieces of a long text", withFirst.joined() == long && withFirst.count <= CleanupPieces.pieces(long, size: 60).count + 1,
            "\(withFirst.count)")
        let bare = (0..<900).map { $0 % 40 == 39 ? "and" : "word" }.joined(separator: " ")
        check("speech without full stops is cut too", CleanupPieces.pieces(bare, size: 120).joined() == bare && CleanupPieces.pieces(bare, size: 120).count > 4)
        check("a correction is not cut off from what it corrects",
            CleanupPieces.pieces("We meet at five. No, wait, at six. Bring cake.", size: 3) == ["We meet at five. No, wait, at six. ", "Bring cake."])
        let parts = Cleaner.parts("Hi Lena,\n\nThanks for the drawings.\nJonas", size: 120)
        // An address is one thing, however many words it is made of.
        let address = "Send it to m-ari-lo.ek@harbor-mail.example.com because Mari reads that."
        let bent = "Send it to m-a-r-i-l-o.ek@harbor-mail.example.com because Mari reads that."
        check("an address the model wrote differently is put back whole",
            CleanupStep.addresses(in: address) == ["m-ari-lo.ek@harbor-mail.example.com"]
                && CleanupGuard.check(bent, said: address, protected: CleanupStep.addresses(in: address)).text == address,
            CleanupGuard.check(bent, said: address, protected: CleanupStep.addresses(in: address)).text)
        let links: [(String, [String])] = [
            ("see https://docs.garden.example/plan/v2, then call me", ["https://docs.garden.example/plan/v2"]), ("open src/dates/parse.js.", ["src/dates/parse.js"]),
            ("it is in ~/notes/roof.md or /etc/hosts.conf", ["~/notes/roof.md", "/etc/hosts.conf"]), ("he and/or she, 3/4 of it, km/h", []), ("at 7.30 on 3.5.", []),
            ("mail anna@example.org.", ["anna@example.org"]),
        ]
        let wrong = links.filter { CleanupStep.addresses(in: $0.0) != $0.1 }.map { "\($0.0): \(CleanupStep.addresses(in: $0.0))" }
        check("addresses, links and paths are found, and nothing else", wrong.isEmpty, "\(wrong)")
        check("line breaks are kept outside the model", parts.map { $0.text + $0.glue }.joined() == "Hi Lena,\n\nThanks for the drawings.\nJonas" && parts.count == 3)
    }

    private static func cleanChecks(_ check: Checker) {
        for text in ["I'll send you the draft tomorrow morning.", "Does the train stop in Bern?"] {
            check("clean text needs no model: \(text)", CleanupPieces.isClean(text, glossary: []))
        }
        for text in [
            "I'll, um, send it.", "I sent the the draft.", "Meet me at five.", "Put it on the left on the right side.", "On Monday, no, on Tuesday.", "send it now",
            "Does the train stop in Bern.", "You know the answer.", "First, call the bank.",
        ] { check("this still goes to the model: \(text)", !CleanupPieces.isClean(text, glossary: [])) }
        check("a name to be spelled goes to the model", !CleanupPieces.isClean("Ask Keddy about it.", glossary: ["Kedi (a person's name)"]))
        check("a name spelled right does not", CleanupPieces.isClean("Ask Kedi about it.", glossary: ["Kedi (a person's name)"]))
    }

    private static func takenBackChecks(_ check: Checker) {
        func back(_ text: String) -> String { CleanupPieces.withoutTakenBack(text) }
        for (said, left) in [
            ("The door is red. Paint it blue. Scratch that. Paint it white.", "The door is red. Paint it white."),
            ("The answer is no. Scratch that. The answer is maybe.", "The answer is maybe."),
            ("Send it at 5 p.m. on Friday. Scratch that. Send it on Monday.", "Send it on Monday."),
            ("Let's meet at 2:30 p.m. Scratch that. Let's meet on Friday.", "Let's meet on Friday."),
            ("Call at 2:30 p.m. Pacific. Scratch that. Call on Friday.", "Call on Friday."),
            ("Let's go to... the beach. Scratch that. Let's stay home.", "Let's stay home."),
            ("Ask Dr. Weber. Hmm, no, scratch that. Ask Ines.", "Ask Ines."),
            ("We fly there. Scratch that, we take the train.", "We take the train."),
            ("Hi Marek\nI'll be there at five. Scratch that. I'll be there at six.", "Hi Marek\nI'll be there at six."),
            ("Hi Anna,\n\nThanks for the drawings.\n\nI will send the contract. Scratch that. I will send the draft.", "Hi Anna,\n\nThanks for the drawings.\n\nI will send the draft."),
            ("Milk\nEggs\nBread. Scratch that. Butter.", "Milk\nEggs\nButter."),
            ("Shopping\nMilk\nEggs. Scratch that.\nBread.", "Shopping\nMilk\nBread."),
        ] { check("scratch that takes back one sentence: \(said.debugDescription)", back(said) == left, back(said).debugDescription) }
        for text in [
            "He told me to scratch that itch.", "I never mind the rain.", "Never mind.", "Scratch that.", "She said never mind and hung up.", "Call him. Scratch that.",
            "There is an old handler in the settings file. Delete that. Then run the tests.", "The header is ugly. Delete that, and rename the footer.",
            "Look at the function foo. It's dead code. Delete that.", "The workers voted. Strike that. Then talk.", "Remove the banner. Strike that from the plan.",
            "I can't come on Friday. Never mind. We will find another day.", "Did you get the invoice? Never mind, I found it.",
            "The paint is dry. Scratch that and look again.", "The lock is dirty. Scratch that with a coin.", "Milk\nScratch that. Eggs.", "Read the label. Scratch that, and tell me the code.",
        ] { check("nothing is taken back from: \(text.debugDescription)", back(text) == text, back(text).debugDescription) }
        for (text, count) in [("Come at 5 p.m. on Tuesday. Bring the badge.", 2), ("Ask J. Weber. He knows.", 2), ("See No. 5 first. Then go.", 2), ("It ends at 5 p.m. We leave then.", 2), ("Wait... what is this? No idea.", 2)] {
            check("sentences of \(text)", CleanupPieces.sentences(text).count == count, "\(CleanupPieces.sentences(text))")
        }
        let list = "Six things for the studio move that we have to finish before the end of the month, as we said. " + "One, call the landlord about the keys and the deposit for the old rooms. "
            + "Two, rent a van that is big enough for the desks and the shelves. Three, call the bank about the loan. Four, order tape for the studio. Five, pack the lamps. Six, send the invoice to the landlord."
        check("a counted list stays in one piece", CleanupPieces.pieces(list, size: 60).count == 1, "\(CleanupPieces.pieces(list, size: 60).count)")
    }

    /// What two reviews found, and more of the same kind. `nil` is a result that
    /// has to go through untouched, otherwise the text that has to come out.
    private static func reviewChecks(_ check: Checker) {
        let cases: [(said: String, written: String, delivered: String?)] = [
            // Amounts that are right stay, wrong ones go back whole.
            ("it costs a thousand dollars", "It costs $1,000.", nil), ("we raised two and a half million dollars", "We raised $2.5 million.", nil),
            ("the budget is half a million dollars", "The budget is $500,000.", nil), ("point five percent of them failed", "0.5% of them failed.", nil),
            ("it is ten times faster", "It is 10x faster.", nil), ("It's only twelve and a half euros.", "It's only \u{20ac}12.50.", nil), ("we need a dozen eggs", "We need 12 eggs.", nil),
            ("it was minus five degrees", "It was -5 degrees.", nil), ("one and a half hours left", "1.5 hours left.", nil),
            ("it costs fifteen dollars", "It costs $50.", "It costs fifteen dollars."), ("it is ten times faster", "It is 20x faster.", "It is ten times faster."),
            ("About twenty percent of the parts were damaged", "20% of the parts were damaged.", "About twenty percent of the parts were damaged."),
            ("a dozen eggs please", "10 eggs, please.", "A dozen eggs please."), ("minus five degrees today", "5 degrees today.", "Minus five degrees today."),
            // The first of two versions, kept instead of the second.
            ("Put the button on the left on the right side of the header.", "Put the button on the left side of the header.", "Put the button on the left on the right side of the header."),
            ("Meet at the bank at the station near the bridge.", "Meet at the bank near the bridge.", "Meet at the bank at the station near the bridge."),
            ("Paint it in red in green for the kids in the hall.", "Paint it in red for the kids in the hall.", "Paint it in red in green for the kids in the hall."),
            ("Put the button on the left on the right side of the header.", "Put the button on the right side of the header.", nil),
            // Orders that begin alike.
            ("Fix the login bug. Fix the signup bug. Then ship.", "Fix the signup bug. Then ship.", "Fix the login bug. Fix the signup bug. Then ship."),
            ("Send the invoice to Anna. Send the contract to Ben. Send the report to Carl.", "Send the report to Carl.", "Send the invoice to Anna. Send the contract to Ben. Send the report to Carl."),
            ("I paid Marta two hundred dollars and I paid Oskar three hundred dollars.", "I paid Oskar $300.", "I paid Marta two hundred dollars and I paid Oskar three hundred dollars."),
            ("Don't call Anna, call Ben.", "Call Ben.", "Don't call Anna, call Ben."), ("we have two or three options", "We have 3 options.", "We have two or three options."),
            ("Open the door, open the window.", "Open the window.", "Open the door, open the window."), ("the red box and the blue box go upstairs", "The blue box goes upstairs.", "The red box and the blue box go upstairs."),
            ("Ask Ines or ask Bram.", "Ask Bram.", "Ask Ines or ask Bram."),
            // Words of correction that correct nothing.
            ("Restart the server, wait ten seconds, then run the tests.", "Wait 10 seconds, then run the tests.", "Restart the server, wait ten seconds, then run the tests."),
            ("Never restart the server, wait for me.", "Wait for me.", "Never restart the server, wait for me."), ("Don't deploy, wait for Marta.", "Wait for Marta.", "Don't deploy, wait for Marta."),
            ("Use tabs instead of spaces.", "Use spaces.", "Use tabs instead of spaces."), ("Use Postgres instead of MySQL.", "Use MySQL.", "Use Postgres instead of MySQL."),
            ("We need fifteen chairs, sorry for the late notice.", "Sorry for the late notice.", "We need fifteen chairs, sorry for the late notice."),
            ("The server is down. Sorry about that. Marta is on it.", "Marta is on it.", "The server is down. Sorry about that. Marta is on it."),
            ("Lock the door, I mean it.", "I mean it.", "Lock the door, I mean it."), ("I would rather stay home than drive.", "I would drive.", "I would rather stay home than drive."),
            // An order, a "never", a "not" or a number goes only when it was clearly taken back.
            ("Never deploy on Friday, sorry, ask Marta.", "Ask Marta.", "Never deploy on Friday, sorry, ask Marta."), ("Don't touch the config, sorry, call Marta first.", "Call Marta first.", "Don't touch the config, sorry, call Marta first."),
            ("The invoice is late, sorry, send it to Anna.", "Send it to Anna.", "The invoice is late, sorry, send it to Anna."), ("The build is broken, oops, push the fix.", "Push the fix.", "The build is broken, oops, push the fix."),
            ("Don't merge it yet. Sorry, run the tests first.", "Run the tests first.", "Don't merge it yet. Sorry, run the tests first."), ("The oven is still on, wait, open the window.", "Open the window.", "The oven is still on, wait, open the window."),
            ("Lock the shed, no wait, feed the cat.", "Feed the cat.", "Lock the shed, no wait, feed the cat."), ("We never paint in winter, actually no, buy the paint.", "Buy the paint.", "We never paint in winter, actually no, buy the paint."),
            ("I left ninety euros there, sorry, ring the bell.", "Ring the bell.", "I left ninety euros there, sorry, ring the bell."), ("Water the ferns, I mean, close the gate.", "Close the gate.", "Water the ferns, I mean, close the gate."),
            ("Fix the login bug fix the signup bug then ship", "Fix the signup bug, then ship.", "Fix the login bug fix the signup bug then ship."), ("Update the docs update the tests and ship", "Update the tests and ship.", "Update the docs update the tests and ship."),
            ("Send the invoice send the contract and call me", "Send the contract and call me.", "Send the invoice send the contract and call me."), ("I paid the baker I paid the florist", "I paid the florist.", "I paid the baker I paid the florist."),
            ("bring two bring five chairs", "Bring 5 chairs.", "Bring two bring five chairs."), ("she arrives on Sunday on Monday after work", "She arrives on Monday after work.", "She arrives on Sunday on Monday after work."),
            ("Send it to Dana, sorry, send it to Ben.", "Send it to Ben.", nil), ("We need four, sorry, six chairs.", "We need 6 chairs.", nil), ("Ask Bram, no, Ines about it.", "Ask Ines about it.", nil),
            ("Put it in the garage, no wait, the shed.", "Put it in the shed.", nil), ("I can, no, I can't come.", "I can't come.", nil), ("rename it to load user, no, fetch user", "Rename it to fetch user.", nil),
            // Halves of the day.
            ("the meeting is at three pm", "The meeting is at 3 AM.", "The meeting is at three pm."), ("Wake me at seven.", "Wake me at 7 AM.", "Wake me at seven."), ("Wake me at seven.", "Wake me at 7 a.m.", "Wake me at seven."),
            ("The flight lands at eleven pm.", "The flight lands at 11.", "The flight lands at eleven pm."), ("it leaves at quarter past six in the morning", "It leaves at 6:15 AM.", nil),
            ("call me at three p.m.", "Call me at 3 PM.", nil), ("we eat at eight in the evening", "We eat at 8 PM.", nil),
            // Put back means as said.
            ("My extension is five five five.", "My extension is 5555.", "My extension is five five five."), ("You want to split it fifty fifty.", "You want to split it 50/50?", "You want to split it fifty fifty."),
            ("You moved here in twenty twenty.", "You moved here in 2020?", "You moved here in twenty twenty."), ("the code is nine nine", "The code is 9.", "The code is nine nine."),
            // Questions.
            ("Can you send the file to Anna?", "You can send the file to Anna.", "Can you send the file to Anna?"), ("Is the build green?", "The build is green.", "Is the build green?"),
            ("Why did the build fail?", "The build failed.", "Why did the build fail?"), ("Should we use Postgres or MySQL?", "We should use Postgres.", "Should we use Postgres or MySQL?"),
            ("What is the capital of France?", "The capital of France is Paris.", "What is the capital of France?"), ("How do I revert a commit?", "Use git revert.", "How do I revert a commit?"),
            ("What time is it in Tokyo?", "It is 9 PM in Tokyo.", "What time is it in Tokyo?"), ("can you tell marta that the fifteen chairs are here", "Can you tell Marta that the 50 chairs are here?", "Can you tell marta that the fifteen chairs are here?"),
            // The same without a mark.
            ("is it done", "It is done.", "Is it done?"), ("did Marta send the invoice", "Marta sent the invoice.", "Did Marta send the invoice?"), ("should we ship it on Friday", "We should ship it on Friday.", "Should we ship it on Friday?"),
            ("does it work on Linux", "It works on Linux.", "Does it work on Linux?"), ("Can you check why the tests fail.", "You can check why the tests fail.", "Can you check why the tests fail."),
            ("what is the capital of France", "The capital of France is Paris.", "What is the capital of France?"), ("how do I revert a commit", "Use git revert.", "How do I revert a commit?"),
            ("so where are the keys", "The keys are on the table.", "So where are the keys?"), ("will the paint dry by noon", "The paint will dry by noon.", "Will the paint dry by noon?"), ("how many chairs do we have", "We have many chairs.", "How many chairs do we have?"),
            ("is it done", "Is it done?", nil), ("what I need is a break", "What I need is a break.", nil), ("do the dishes before lunch", "Do the dishes before lunch.", nil), ("when you arrive call me", "When you arrive, call me.", nil),
            // Two numbers are not one.
            ("The meeting starts at nine at ten in the big room.", "The meeting starts at 9:10 in the big room.", "The meeting starts at nine at ten in the big room."),
            ("be there between two and thirty past", "Be there between 2:30 past.", "Be there between two and thirty past."), ("it takes from five to fifteen minutes", "It takes from 5:15 minutes.", "It takes from five to fifteen minutes."),
            ("the bus leaves at nine ten", "The bus leaves at 9:10.", nil), ("we won three to two", "We won 3-2.", "We won three to two."),
            // Signs a word cannot be taken from.
            ("heat it to one hundred eighty degrees", "Heat it to 180\u{b0}C.", "Heat it to one hundred eighty degrees."), ("It is five degrees celsius.", "It is 5\u{b0}C.", nil), ("it is twenty degrees outside", "It is 20\u{b0} outside.", nil),
            ("It takes less than five minutes.", "It takes <5 minutes.", nil), ("about nine meters of rope", "~9 meters of rope.", "About nine meters of rope."), ("it weighs plus or minus a kilo", "It weighs \u{b1}a kilo.", "It weighs plus or minus a kilo."),
            // Lists.
            ("Five, order tape for the studio. Six, send the invoice to the landlord.", "5. Order tape for the studio\n6. Send the invoice to the landlord", nil),
            ("Three, call the bank about the loan. Four, order tape for the studio.", "3. Call the bank about the loan.\n4. Order tape for the studio.", nil),
            ("Seventh, water the plants. Eighth, feed the cat.", "7. Water the plants\n8. Feed the cat", nil),
            // Other languages.
            ("Hat er um neun Zeit f\u{fc}r uns alle.", "Hat er um neun Zeit f\u{fc}r uns alle?", nil), ("Er hat das gestern nicht gesagt.", "Er hat das gestern gesagt.", "Er hat das gestern nicht gesagt."),
            ("Non voglio andare a Roma domani mattina.", "Voglio andare a Roma domani mattina.", "Non voglio andare a Roma domani mattina."),
            ("Ne partez pas demain avec les enfants.", "Partez demain avec les enfants.", "Ne partez pas demain avec les enfants."),
            ("Nous nous voyons demain avec les enfants.", "Nous voyons demain les parents.", "Nous nous voyons demain avec les enfants."),
            ("Wir treffen uns, \u{e4}hm, wir treffen uns am Freitag vor dem Rathaus", "Wir treffen uns am Freitag vor dem Rathaus.", nil),
            // Numbers nobody said, and limits turned around.
            ("send me the chairs", "Send me the 5 chairs.", "Send me the chairs."), ("send me a few chairs", "Send me 3 chairs.", "Send me a few chairs."), ("meet me tomorrow evening", "Meet me tomorrow at 7.", "Meet me tomorrow evening."),
            ("it takes less than five minutes", "It takes more than 5 minutes.", "It takes less than 5 minutes."), ("some tests pass", "All tests pass.", "Some tests pass."),
            ("I might send it tomorrow", "I will send it tomorrow.", "I might send it tomorrow."), ("turn off the light", "Turn on the light.", "Turn off the light."), ("walk up the stairs", "Walk down the stairs.", "Walk up the stairs."),
            ("lock it before you leave", "Lock it after you leave.", "Lock it before you leave."), ("we should ask them", "We must ask them.", "We should ask them."),
            // Another order, and things written twice.
            ("Call Anna about the lease. Book the big room for Tuesday.", "Book the big room for Tuesday. Call Anna about the lease.", "Call Anna about the lease. Book the big room for Tuesday."),
            ("Marta told Oskar about it.", "Oskar told Marta about it.", "Marta told Oskar about it."),
            ("The build failed. It failed because the key was missing. Marta fixed it.", "The build failed. It failed because the key was missing. It failed because the key was missing. Marta fixed it.", "The build failed. It failed because the key was missing. Marta fixed it."),
            // Two things are not one.
            ("You could use the small pot, the blue pot for the soup.", "You could use the small blue pot for the soup.", "You could use the small pot, the blue pot for the soup."),
            ("Take the long rope, the thin rope for the tent.", "Take the long thin rope for the tent.", "Take the long rope, the thin rope for the tent."),
            ("Ask the new doctor the old doctor about it.", "Ask the new old doctor about it.", "Ask the new doctor the old doctor about it."),
            ("Open the front door, the green door, for the movers.", "Open the front green door for the movers.", "Open the front door, the green door for the movers."),
            ("Use the test server, the backup server for the demo.", "Use the test backup server for the demo.", "Use the test server, the backup server for the demo."),
            // Two statements stay two.
            ("I do not remember, that is the second key, the first one is in the drawer.", "I do not remember that is the second key; the first one is in the drawer.", "I do not remember, that is the second key, the first one is in the drawer."),
            ("I don't know, it works on my machine.", "I don't know it works on my machine.", "I don't know, it works on my machine."),
            ("She said nothing. He was late.", "She said nothing he was late.", "She said nothing. He was late."), ("I forgot, we have a key.", "I forgot we have a key.", "I forgot, we have a key."),
            ("I can't see, there is a wall.", "I can't see there is a wall.", "I can't see, there is a wall."), ("I'm not sure, they left early.", "I'm not sure if they left early.", "I'm not sure, they left early."),
            ("I don't know, that is the old plan.", "I don't know if that is the old plan.", "I don't know, that is the old plan."), ("I don't know, it works on my machine.", "I don't know; it works on my machine.", nil),
            ("I can't remember, um, that was the last one.", "I can't remember. That was the last one.", nil), ("Yesterday, we went to the lake.", "Yesterday we went to the lake.", nil),
            ("So, I think we are done.", "So I think we are done.", nil), ("I wonder whether it fits.", "I wonder if it fits.", nil),
            // An "or", an "and" and an "if" nobody said.
            ("Usually it is a paper folder, a paper label, but that is rare.", "Usually it is a paper folder or a paper label, but that is rare.", "Usually it is a paper folder, a paper label, but that is rare."),
            ("Bring a coat, a scarf, a hat.", "Bring a coat, a scarf, or a hat.", "Bring a coat, a scarf, a hat."), ("Bring a coat, a scarf, a hat.", "Bring a coat, a scarf, and a hat.", nil),
            ("call Ines and Bram", "Call Ines or Bram.", "Call Ines and Bram."), ("send the red or the blue one", "Send the red and the blue one.", "Send the red or the blue one."),
            ("the light is off, the door is open", "The light is off because the door is open.", "The light is off, the door is open."), ("we leave at noon, the shop closes", "We leave at noon unless the shop closes.", "We leave at noon, the shop closes."),
            ("I like it, it is slow", "I like it, but it is slow.", "I like it, it is slow."),
            // Another thing became the subject.
            ("The funnel is like this service offering is a good idea, engagement patterns, then leading people to the shop.", "The funnel is a good idea: this service offering, engagement patterns, then leading people to the shop.",
                "The funnel is like this service offering is a good idea, engagement patterns, then leading people to the shop."),
            // Real corrections still work.
            ("we met the British no the French team", "We met the French team.", nil), ("how many households uh rather housing units are there", "How many housing units are there?", nil),
            ("send the invoice no sorry the receipt to Anna", "Send the receipt to Anna.", nil), ("there is no budget and no staff", "There is no staff.", "There is no budget and no staff."),
            ("Oskar has no car.", "Oskar has a car.", "Oskar has no car."), ("I'm sorry, I can't make it on Monday.", "I can make it on Monday.", "I'm sorry, I can't make it on Monday."),
            ("Send it to Dana, actually no, send it to Ben.", "Send it to Ben.", nil), ("Can you book it for four, sorry, for six people?", "Can you book it for 6 people?", nil),
            ("I'll be there Monday, no wait, Tuesday.", "I'll be there Tuesday.", nil), ("we need we need three more days", "We need 3 more days.", nil),
        ]
        for item in cases {
            let bare = CleanupGuard.undressed(item.written, said: item.said)
            let result = CleanupGuard.check(bare, said: item.said)
            check("\(item.said.debugDescription) as \(item.written.debugDescription)", result.text == item.delivered ?? item.written, "\(result.text.debugDescription) \(result.findings.map { "\($0.reason.rawValue) \($0.words)" })")
        }
        let moved = CleanupGuard.check("Copy the data. Stop the old server. Start the new server.", said: "Stop the old server. Copy the data. Start the new server.").text
        check("nothing is lost or doubled when sentences change places", ["Stop the old server.", "Copy the data.", "Start the new server."].allSatisfy { moved.components(separatedBy: $0).count == 2 } && moved.first?.isLetter == true, moved)
    }

    private static func habitChecks(_ check: Checker) {
        let past: [CleanupHabits.Example] = [
            .init(said: "The pull request for the login page is ready.", wanted: "The PR for the login page is ready."),
            .init(said: "Tell Marta the parcel is there.", wanted: "Tell Marta the parcel is there."),
            .init(said: "Restart the server.", wanted: "Restart the staging server, never the production one."),
        ]
        let picked = CleanupHabits.pick(past, for: "um can you look at my pull request")
        check("a correction of the same words is picked", picked == [past[0]], "\(picked.map(\.wanted))")
        check("nothing is picked for something else", CleanupHabits.pick(past, for: "the soup was cold").isEmpty)
        let habits = past.flatMap(CleanupHabits.changes)
        check("what was only added to one text is no habit", habits == [.init(lost: ["pull", "request"], added: ["pr"])], "\(habits)")
        let good = CleanupGuard.check("Can you look at my PR?", said: "can you look at my pull request", habits: habits)
        check("a correction made before may be made again", good.findings.isEmpty)
        let bad = CleanupGuard.check("Restart the staging server.", said: "restart the server", habits: habits)
        check("words of another text are refused", bad.text == "Restart the server.", bad.text)
        let soft = CleanupHabits.changes(.init(said: "a shitty week", wanted: "a rough week"))
        check("softened swearing is never a habit", soft.isEmpty)
    }

    /// Nothing anybody says may stop the app: words that mean something to the
    /// reader or the guard, in every place and in any order, the same each time.
    private static func brokenChecks(_ check: Checker) {
        let words = ["minus", "negative", "point", "half", "a", "and", "one", "twenty", "nineteen", "hundred", "thousand", "million", "dozen", "dollars", "cents", "$", "$5", "%", "\u{b0}", "20\u{b0}C", "-", "-5", "1.", "3.5",
            "am", "p.m.", "a.m", "quarter", "past", "to", "x", "10x", "dot", "no", "not", "wait", "sorry", "rather", "or", "I", "mean", "never", "mind", "scratch", "that", "um", "uh", ",", ".", "?", "\n", "Anna", "send", "the",
            "\u{1F600}", "\u{e9}t\u{e9}", "can't", "'", "\"", "1,000", "first", "oh"]
        var seed: UInt64 = 7
        func next(_ count: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((seed >> 33) % UInt64(count)) }
        func text() -> String { (0..<next(9)).map { _ in words[next(words.count)] }.joined(separator: " ") }
        for word in words { for other in words { _ = SpokenWords.read(word + " " + other) } }
        var ends = 0
        for _ in 0..<3_000 {
            let (said, wrote) = (text(), text())
            _ = CleanupPieces.withoutTakenBack(said)
            _ = CleanupPieces.isClean(said, glossary: [])
            let bare = CleanupGuard.undressed(wrote, said: said)
            _ = CleanupGuard.check(bare, said: said, terms: ["Anna"], style: ends % 2 == 0 ? .tidy : .rewrite)
            ends += 1
        }
        check("no order of words stops the app", ends == 3_000 && SpokenWords.read("plus or minus").count == 3)
    }

    private static func sampleChecks(_ check: Checker) {
        let all = CleanupSample.tuning + CleanupSample.final + CleanupSample.habits + CleanupSample.wrongTuning + CleanupSample.wrongFinal
        let unready = all.filter { !CleanupBench.mark($0.gold, $0, style: .tidy).isReady }
        check("the wanted texts pass their own marking", unready.isEmpty, "\(all.count) dictations, \(unready.map(\.id))")
        // As in the app. "Never mind" stays the way it was said, and so may two versions without a word between them.
        func reached(_ text: String) -> String { CleanupPieces.withoutTakenBack(SpokenForms.apply(text, place: .prose).text) }
        let refused = all.filter { !$0.raw.contains("Never mind") && $0.category != "nocue" && !CleanupGuard.check($0.gold, said: reached($0.raw), terms: $0.dictionary + $0.screen, habits: $0.usableHabits.flatMap(CleanupHabits.changes)).findings.isEmpty }
        let why = refused.map { one in one.id + " " + CleanupGuard.check(one.gold, said: reached(one.raw), terms: one.dictionary + one.screen).findings.map { "\($0.reason) \($0.words)" }.joined(separator: ", ") }
        check("the guard lets the wanted texts through, but for one in doubt", refused.count <= 1, "\(why)")
        let ids = Set(CleanupSample.tuning.map(\.raw))
        check("no final dictation was tuned on", !CleanupSample.final.contains { ids.contains($0.raw) })
    }
}
