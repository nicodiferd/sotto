import Foundation

/// Errors that read well: no other day, person, product or "will" for a
/// "should" gets into a sentence that was heard right. No model is needed.
@MainActor
enum CleanupMeaningTests {
    private static func result(_ cleaned: String, _ said: String, _ terms: [String] = [], _ style: AppSettings.CleanupStyle = .tidy) -> String {
        CleanupGuard.check(cleaned, said: said, terms: terms, style: style).text
    }

    static func run(_ model: AppModel, _ check: CleanupTests.Checker) async {
        nameChecks(check)
        endingChecks(check)
        forceChecks(check)
        ruleChecks(check)
        await decidedChecks(model, check)
        await placeChecks(model, check)
        stumbleChecks(check)
        await undecidedChecks(model, check)
        await screenChecks(model, check)
    }

    // MARK: What the checks must let through

    private static func stumbleChecks(_ check: CleanupTests.Checker) {
        for (said, cleaned) in [
            ("I can, let me check the logs first.", "Let me check the logs first."), ("We should, I think we can ship it.", "I think we can ship it."),
            ("This will, the script should run at night.", "The script should run at night."), ("The server is was down all night.", "The server was down all night."),
            ("There is are two of them.", "There are two of them."), ("can could you call him", "Could you call him?"),
        ] {
            let text = result(cleaned, said)
            check("a broken-off start goes: \(said)", text == cleaned, text)
        }
        for (said, cleaned) in [
            ("You must, however, turn it off.", "You, however, turn it off."), ("We should, if possible, ship it.", "We, if possible, ship it."), ("Only then should we ship it.", "Only then we ship it."),
            ("When you can, send me the logs.", "Send me the logs."), ("We should, if possible, ship it today.", "If possible, ship it today."),
        ] {
            let text = result(cleaned, said)
            check("but not one that counts: \(said)", text == said, text)
        }
        for (said, cleaned) in [
            ("The party was at my, at our house.", "The party was at our house."), ("It's in this, in that folder.", "It's in that folder."), ("This is for your, for my team.", "This is for my team."),
            ("Put that in your, in my calendar.", "Put that in my calendar."),
        ] {
            let text = result(cleaned, said)
            check("versions that begin alike: \(said)", text == cleaned, text)
        }
        for (said, first) in [("Put the lamp above it below it.", "Put the lamp above it."), ("Stand behind me beside me.", "Stand behind me."),
            ("So put the button above the, um, below the header.", "Put the button above the header."), ("It will be, it should be ready on Friday.", "It will be ready on Friday.")] {
            let text = result(first, said)
            check("never the first version alone: \(said)", text != first, text)
        }
        for (said, cleaned) in [
            ("I build the app yesterday and it crashed.", "I built the app yesterday and it crashed."), ("We spend two hours on it yesterday.", "We spent 2 hours on it yesterday."),
            ("They choose the blue one last week.", "They chose the blue one last week."), ("He write to me last week.", "He wrote to me last week."),
        ] {
            let text = result(cleaned, said)
            check("a last sound that was not heard: \(cleaned)", text == cleaned, text)
        }
        for (said, cleaned) in [("Anna will join us at 3.", "Anna's joining us at 3."), ("The deploy is currently failing.", "The deploy's failing.")] {
            let text = result(cleaned, said)
            check("no word goes behind a short form: \(said)", text == said || text == cleaned, text)
        }
        for (said, cleaned) in [
            ("um the endpoint returns a four oh four when the token is expired", "The endpoint returns a 404 when the token is expired."), ("um let's meet at nine oh five", "Let's meet at 9:05."),
            ("um bump it to zero point four point three", "Bump it to 0.4.3."), ("um it is twenty four oh well", "It is 24, oh well."),
        ] {
            let text = result(cleaned, said)
            check("digits said one by one: \(cleaned)", text == cleaned, text)
        }
        for (said, cleaned) in [("It was four, oh, five of them.", "It was 405 of them."), ("It returns a four oh four.", "It returns a 440."), ("Bump it to one point four point three.", "Bump it to 1.4.2.")] {
            let text = result(cleaned, said)
            check("but no other number: \(said)", text != cleaned, text)
        }
        for style in AppSettings.CleanupStyle.allCases {
            for (said, cleaned) in [("The server is down all night.", "The server's down all night."), ("Anna is late again.", "Anna\u{2019}s late again.")] {
                let text = result(cleaned, said, [], style)
                check("a short form stays one (\(style.rawValue)): \(cleaned)", text == cleaned, text)
            }
        }
    }

    private static let harbor = NameChooser.Spot(
        words: 3..<5, heard: "harbor line", term: VocabularyTerm(text: "Harborline"), chance: 0.4, text: "Harborline", isPlain: true)

    /// A question that nobody had time for decides nothing.
    private static func undecidedChecks(_ model: AppModel, _ check: CleanupTests.Checker) async {
        let before = HearStep.hearAgain
        defer { HearStep.hearAgain = before }
        HearStep.hearAgain = { _ in .made("send it to harbor line", doubts: [harbor]) }
        let tools = DictationTools(store: model.store, settings: model.settings, models: ModelStatus(), transcriber: model.transcriber, cleaner: model.cleaner)
        var draft = Draft(id: "undecided")
        draft.isAnotherTry = true
        draft = await HearStep.run(draft, tools)
        var heard = Transcriber.Heard.made("send it to harbor line", doubts: [harbor])
        let models = ModelStatus()
        models.polish = .ready
        let (questions, enabled) = (model.settings.isOn(.nameQuestions), model.settings.cleanupEnabled)
        model.settings.setOn(.nameQuestions, true)
        model.settings.cleanupEnabled = true
        let ready = DictationTools(store: model.store, settings: model.settings, models: models, transcriber: model.transcriber, cleaner: model.cleaner)
        let settled = await HearStep.settle(&heard, ready, answers: [NameJudge.question(harbor, words: heard.originalWords): -8])
        model.settings.setOn(.nameQuestions, questions)
        model.settings.cleanupEnabled = enabled
        check("one that was answered with no is", settled.refused == [harbor] && heard.text == "send it to harbor line", "\(settled)")
        check("a doubt nobody answered is not decided", draft.heard == "send it to harbor line" && draft.context.notMeant.isEmpty, "\(draft.heard) \(draft.context.notMeant)")
    }

    /// Names from the screen that nobody said are not written down.
    private static func screenChecks(_ model: AppModel, _ check: CleanupTests.Checker) async {
        let settings = model.settings, enabled = settings.cleanupEnabled
        settings.cleanupEnabled = true
        defer { settings.cleanupEnabled = enabled }
        let models = ModelStatus()
        models.polish = .ready
        var tools = DictationTools(store: model.store, settings: settings, models: models, transcriber: model.transcriber, cleaner: model.cleaner)
        func places(_ offered: String, _ said: String = "um Harborline is late with the bill") async -> [KeptPlace] {
            tools.clean = { request, _, _ in
                CleanupOutcome(text: "Harborline is late with the bill.", restored: 1, kept: [KeptPlace(kept: "Harborline is late with the bill.", offered: offered, reasons: ["name"])])
            }
            var draft = Draft(id: "screen")
            draft.heard = said
            draft.context.names = ["Harborview Garden"]
            return await PersonalStep.cleanup(draft, tools).places
        }
        let name = await places("Harborview is late with the bill."), owned = await places("Harborview's late with the bill.")
        check("a name from the screen is not kept", name.isEmpty && owned.isEmpty, "\(name) \(owned)")
        let other = await places("Harborline was late with the bill.")
        check("other places are", other.count == 1, "\(other)")
        let own = await places("Harborview is late with the bill.", "um Harborline is late with the bill and Harborview too")
        check("also with a name that was said", own.count == 1, "\(own)")
    }

    // MARK: Past corrections

    private static func ruleChecks(_ check: CleanupTests.Checker) {
        let marek = VocabularyTerm(text: "Maren", aliases: ["Marten"], kind: .person)
        func usable(_ pairs: [(String, String)], notNow: Set<Int> = [], used: Set<String> = [], terms: [VocabularyTerm] = []) -> Int {
            CleanupHabits.usable(
                pairs.enumerated().map { (.init(said: $1.0, wanted: $1.1), notNow.contains($0)) },
                .init(terms: terms, isEveryday: English.isEverydayWord, isName: English.isNameSpelling, isUsed: used.contains)).count
        }
        let twice = [("Open graph anna first.", "Open Grafana first."), ("The board in graph anna is empty.", "The board in Grafana is empty.")]
        check("a misheard word fixed once is no example", usable([twice[0]]) == 0)
        check("fixed in two dictations it is", usable(twice) == 2)
        check("Not Now means not now", usable(twice, notNow: [0]) == 0)
        check("a word that was left alone elsewhere was heard right", usable(twice, used: ["graph anna"]) == 0)
        for (what, one, other) in [
            ("day", "Thursday", "Friday"), ("month", "March", "April"), ("number", "two", "three"), ("version", "Qwen3", "Qwen4"), ("ordinary word", "cash", "cache"), ("name", "Clara", "Carla"), ("name", "Anna", "Ben"), ("half of the day", "tomorrow", "tonight"),
        ] {
            let count = usable([("It is \(one) again.", "It is \(other) again."), ("We said \(one) before.", "We said \(other) before."), ("Is it \(one)?", "Is it \(other)?")])
            check("another \(what) is a change of mind, however often: \(one)", count == 0, "\(count)")
        }
        check("one the owner always wants counts at once", usable([("Ask Marten about it.", "Ask Maren about it.")], terms: [marek]) == 1)
        check("the same words set differently count at once",
            usable([("The data base is slow.", "The database is slow."), ("The pull request is ready.", "The PR is ready."), ("See you. Best, Henrik.", "See you.\n\nBest,\nHenrik")]) == 3)
        check("a change of mind takes its whole text along", usable([("The pull request is due Thursday.", "The PR is due Friday.")]) == 0)
    }

    // MARK: What hearing decided

    private static func decidedChecks(_ model: AppModel, _ check: CleanupTests.Checker) async {
        let term = VocabularyTerm(text: "Notion", kind: .software)
        let text = "Um, the motion of the arm looks wrong."
        var context = DictationContext()
        check("a word like one of the Directory is offered", CleanupStep.glossary("the notian page", [term], context) == ["Notion (software)"])
        context.notMeant = [.init(heard: "notian", wanted: "Notion")]
        check("but not when hearing decided against it", CleanupStep.glossary("the notian page", [term], context).isEmpty)
        check("somewhere else it still is", CleanupStep.glossary("the notien page", [term], context) == ["Notion (software)"])
        let known = CleanupGuard.Knowledge(notMeant: [.init(heard: "motion", wanted: "Notion")])
        let result = CleanupGuard.check("The Notion of the arm looks wrong.", said: text, terms: ["Notion (software)"], known: known).text
        check("nor does the check let it in", result == "The motion of the arm looks wrong.", result)
        var heard = Draft(id: "decided")
        heard.context = context
        heard.context.forgetScreen()
        check("it is forgotten with the screen", heard.context.notMeant.isEmpty)
        check("a name is known by its spelling", English.names(in: "Then Marta and Keddy saw the Harbor.") == ["marta"], "\(English.names(in: "Then Marta and Keddy saw the Harbor."))")
        let named = CleanupGuard.check("I talked to Maria.", said: "I talked to Marta.", terms: ["Maria (a person's name)"], known: .init(names: ["marta"])).text
        check("Marta is not Maria", named == "I talked to Marta.", named)
    }

    // MARK: Places that were kept

    private static func placeChecks(_ model: AppModel, _ check: CleanupTests.Checker) async {
        let kept = CleanupGuard.check("We will ship it. The gate was open.", said: "um we should ship it. The gate was open.").kept
        check("a place that was put back is kept with its reason", kept.map(\.reasons) == [["force"]] && kept.first?.offered == "We will ship it." && kept.first?.kept == "We should ship it.", "\(kept)")
        let place = KeptPlace(kept: "We should ship it.", offered: "We will ship it.", reasons: ["force"])
        check("the cleaned one goes into its place", place.taken(in: "Hello. We should ship it. Bye.") == "Hello. We will ship it. Bye.")
        check("also without the last full stop", place.taken(in: "Hello. We should ship it") == "Hello. We will ship it")
        check("not when it is there twice, or not at all", place.taken(in: "We should ship it. We should ship it.") == nil && place.taken(in: "Something else.") == nil)
        let shown = KeptBlock.underlined("We will ship it.", against: "We should ship it.")
        check("what cleanup had shows nothing as gone", String(shown.characters) == "We will ship it. " && shown.runs.allSatisfy { $0.strikethroughStyle == nil && $0.foregroundColor == nil } && shown.runs.contains { $0.underlineStyle != nil })
        for reason in CleanupGuard.Reason.allCases { check("there are words for \(reason.rawValue)", KeptPlace(kept: "a", offered: "b", reasons: [reason.rawValue]).why.hasPrefix("Cleanup would have")) }
        check("a reason of a later version is no blank", !KeptPlace(kept: "a", offered: "b", reasons: ["later"]).why.isEmpty)

        // Two pieces, and the model fails on the second.
        let cleaner = model.cleaner
        let text = "Um we paint the fence on Monday morning. Uh we should paint the gate on Tuesday."
        await cleaner.setReplay("pretended", replay: { key in
            key.contains("fence") ? CleanupWriting(text: "We paint the fence on Monday morning.", isCutOff: false) : CleanupWriting(text: "", isCutOff: true)
        }, record: nil)
        let half = await cleaner.run(CleanupRequest(text: text), Cleaner.parts(text, size: 5), CleanupPlan(guards: true, pieceWords: 5))
        await cleaner.setReplay("", replay: nil, record: nil)
        check("a piece the model failed on is told", half.refusal == nil && half.refusedPieces == 1 && half.kept.map(\.reasons) == [["length"]] && half.kept.first?.offered == nil, "\(half.kept)")
        check("and History says so", ThreeTexts.failedCaption(1) == "1 part not cleaned up" && ThreeTexts.failedCaption(nil) == nil)

        let (store, controller, id) = (model.store, model.controller, "kept-place")
        _ = try? store.beginRecording(id: id, targetApp: "Mail", audioFile: "kept-place.sjournal")
        store.update(id) { ($0.rawText, $0.cleanText, $0.status) = ("um we should ship it", "We should ship it.", .done) }
        store.updateRun(id) { ($0.cleanup, $0.cleanupPutBack) = ("used", 1) }
        store.keepPlaces([place], of: id)
        check("places are saved with the dictation", store.keptPlaces(id) == [place])
        let raw = (try? store.db.query("SELECT data_enc FROM dictation_kept") { $0.blob(0) })?.compactMap { $0 } ?? []
        check("and sealed", raw.count == 1 && !raw.contains { $0.range(of: Data("ship".utf8)) != nil })
        let quality = Quality.of(store)
        check("Quality counts them", quality.putBack == 1, "\(quality.putBack) of \(quality.asked)")
        controller.useCleaned(place, of: id)
        check("Use the cleaned one takes it", store.item(id)?.deliveredText == "We will ship it." && store.keptPlaces(id).isEmpty && store.item(id)?.rawText == "um we should ship it", store.item(id)?.deliveredText ?? "")
        store.keepPlaces([KeptPlace(kept: "We will ship it.", offered: "We ship it.", reasons: ["force"])], of: id)
        controller.saveEdit(id, text: "We may ship it.")
        controller.useCleaned(KeptPlace(kept: "We may ship it.", offered: "We ship it.", reasons: ["force"]), of: id)
        check("what the owner corrected is never written over", store.item(id)?.deliveredText == "We may ship it.")

        store.updateRun(id) { $0.cleanupFailed = 1 }
        store.keepPlaces([place], of: id)
        controller.replaceCleaned(id, with: "Another text.")
        check("a whole new text has no places of the old one", store.keptPlaces(id).isEmpty && store.runs[id]?.cleanupFailed == nil)
        // Heard again by 4.1, which does not know the places.
        store.keepPlaces([KeptPlace(kept: "we should ship it", reasons: [CleanupRefusal.timeout.rawValue])], of: id)
        store.update(id) { $0.cleanText = "We should ship it." }
        let still = store.item(id).map(store.placesShown)?.count
        store.update(id) { $0.cleanText = "The boat leaves at noon." }
        check("a part that was not cleaned is only shown while it is in the text", still == 1 && store.item(id).map(store.placesShown) == [])
        controller.saveEdit(id, text: "We may ship it.")

        // The question after a fix: closed is no yes.
        store.answerCorrection(id, isAlways: false)
        check("a question that was not answered is remembered", store.corrections.first { $0.id == id }?.correction.isNotNow == true)
        try? store.reload()
        check("also after a restart", store.corrections.first { $0.id == id }?.correction.isNotNow == true)
        store.answerCorrection(id, isAlways: true)
        check("Always takes it back", store.corrections.first { $0.id == id }?.correction.isNotNow == nil)
        let old = try? JSONDecoder().decode(SavedCorrection.self, from: Data(#"{"delivered":"a","wanted":"b"}"#.utf8))
        check("a correction of 4.1 still opens", old == SavedCorrection(delivered: "a", wanted: "b"))
        store.delete(id)
        check("they go with their dictation", (try? store.db.query("SELECT id FROM dictation_kept") { $0.text(0) })?.isEmpty == true)
    }

    private static func nameChecks(_ check: CleanupTests.Checker) {
        for (said, cleaned, term) in [
            ("I met Anna by the gate.", "I met Hanna by the gate.", "Hanna (a person's name)"), ("I promised Daniel a copy.", "I promised Daniela a copy.", "Daniela (a person's name)"),
            ("Open openindex.ts and read it.", "Open OpenCode.ts and read it.", "OpenCode"), ("Put the linen away.", "Put the Linear away.", "Linear"),
        ] {
            let text = result(cleaned, said, [term])
            check("a near name of the Directory stays out: \(term)", text == said, text)
        }
        for (said, cleaned) in [("Read the contract before lunch.", "Read the contact before lunch."), ("I wrote to Martin about it.", "I wrote to Martina about it.")] {
            let text = result(cleaned, said)
            check("two words that look alike are two words: \(cleaned)", text == said, text)
        }
        for (said, cleaned, term) in [("ask keddy about it", "Ask Kedi about it.", "Kedi (a person's name)"), ("is graph anna down", "Is Grafana down?", "Grafana"), ("Tell use Ra that it's done.", "Tell Yusra that it's done.", "Yusra"),
            ("My Rell fixed the gate.", "Myrell fixed the gate.", "Myrell (a person's name)"), ("My Anne fixed the gate.", "Maianne fixed the gate.", "Maianne (a person's name)"),
            ("My Elsa fixed the gate last night.", "Maelsa fixed the gate last night.", "Maelsa (a person's name)")] {
            let found = CleanupGuard.check(cleaned, said: said, terms: [term], known: .init(names: English.names(in: said)))
            let text = found.text
            check("what was misheard is still put right: \(term)", text == cleaned, "\(text) \(found.findings)")
        }
        let typo = result("I received the colour chart.", "I recieved the color chart.")
        check("a spelling is still put right", typo == "I received the colour chart.", typo)
    }

    private static func endingChecks(_ check: CleanupTests.Checker) {
        for (said, first, last) in [
            ("Park the car behind the house in front of the house.", "Park the car behind the house.", "Park the car in front of the house."),
            ("Move the button above the list below the list.", "Move the button above the list.", "Move the button below the list."),
            ("Call me before lunch after lunch.", "Call me before lunch.", "Call me after lunch."),
            ("Take my phone your phone.", "Take my phone.", "Take your phone."),
            ("Move it above the list, no, below the list.", "Move it above the list.", "Move it below the list."),
            ("Leave it upstairs in the box downstairs in the box.", "Leave it upstairs in the box.", "Leave it downstairs in the box."),
        ] {
            for style in AppSettings.CleanupStyle.allCases {
                let wrong = result(first, said, [], style)
                check("never the first version alone (\(style.rawValue)): \(said)", wrong != first, wrong)
            }
            let right = result(last, said)
            check("the version said last may stand: \(said)", right == last || right == said, right)
        }
        for (said, cleaned) in [
            ("The meeting is in the kitchen in the hall.", "The meeting is in the hall."), ("Call the plumber today, no, call the plumber tomorrow.", "Call the plumber tomorrow."),
            ("we need we need more chairs", "We need more chairs."),
        ] {
            let text = result(cleaned, said)
            check("a false start still goes: \(said)", text == cleaned, text)
        }
    }

    private static func forceChecks(_ check: CleanupTests.Checker) {
        for (said, cleaned) in [
            ("We should ship it on Friday.", "We will ship it on Friday."), ("We should ship it on Friday.", "We ship it on Friday."), ("We ship it on Friday.", "We will ship it on Friday."),
            ("You can leave it here.", "You should leave it here."), ("You must turn it off.", "You can turn it off."), ("The gate was open.", "The gate is open."),
            ("The bridge is closed.", "The bridge was closed."), ("It will open next week.", "It would open next week."), ("I could bring the bread.", "I can bring the bread."),
        ] {
            for style in AppSettings.CleanupStyle.allCases {
                let text = result(cleaned, said, [], style)
                check("\(said) is not \(cleaned) (\(style.rawValue))", text == said, text)
            }
        }
        for (said, cleaned) in [
            ("I'll do it, I'm sure it's fine.", "I will do it, I am sure it is fine."), ("there is two chairs left", "There are two chairs left."), ("we should, we should go now", "We should go now."),
            ("I had better go now", "I'd better go now."), ("um can you can you call him", "Can you call him?"),
        ] {
            let text = result(cleaned, said)
            check("the same said properly is fine: \(cleaned)", text == cleaned, text)
        }
        for (said, cleaned) in [
            ("Send the signed contract to the client.", "Send the contract to the client."), ("Bring the ladder tomorrow, please.", "Bring the ladder, please."),
            ("Ask the new neighbor for the cable.", "Ask the neighbor for the cable."),
        ] {
            let text = result(cleaned, said, [], .rewrite)
            check("Rewrite keeps who, what and when: \(said)", text == said, text)
        }
        let short = result("The door is stuck.", "I guess the door is kind of stuck or whatever.", [], .rewrite)
        check("Rewrite still shortens", short == "The door is stuck.", short)
    }
}
