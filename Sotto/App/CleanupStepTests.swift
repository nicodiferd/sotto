import Foundation

/// The cleanup step with its switches, without a model.
@MainActor
enum CleanupStepTests {
    static func run(_ model: AppModel, _ check: CleanupTests.Checker) async {
        let settings = model.settings
        let (saved, style, enabled) = (Feature.cleanupFeatures.map { settings.isOn($0) }, settings.cleanupStyle, settings.cleanupEnabled)
        defer {
            for (feature, isOn) in zip(Feature.cleanupFeatures, saved) { settings.setOn(feature, isOn) }
            (settings.cleanupStyle, settings.cleanupEnabled) = (style, enabled)
        }
        func only(_ on: [Feature]) { for feature in Feature.cleanupFeatures { settings.setOn(feature, on.contains(feature)) } }
        let tools = DictationTools(store: model.store, settings: settings, models: ModelStatus(), transcriber: model.transcriber, cleaner: model.cleaner)
        func step(_ text: String) async -> Draft {
            var draft = Draft(id: "cleanup-test")
            draft.heard = text
            return await CleanupStep.run(draft, tools)
        }

        only([])
        check("all switches off is the cleanup of 0.3.0", CleanupStep.plan(settings, DictationContext()).isThree)
        let kept = await step("Paint it blue. Scratch that. Paint it white.")
        check("scratch that off changes nothing", kept.text == "Paint it blue. Scratch that. Paint it white.")
        for feature in Feature.cleanupFeatures where ![.cleanupTakeBack, .cleanupEarly, .cleanupApps, .cleanupHabits].contains(feature) {
            only([feature])
            check("the switch \(feature.id) does something", !CleanupStep.plan(settings, DictationContext()).isThree)
        }
        // The whole way through the chain, where another step might do it.
        only([.cleanupTakeBack])
        func chain(_ text: String, _ cleanup: AppProfile.Cleanup? = nil) async -> String {
            var draft = Draft(id: "cleanup-chain")
            draft.heard = text
            if let cleanup { draft.context.profile = AppProfile(cleanup: cleanup) }
            return await DictationChain().run(.cleanup, draft, tools).text
        }
        settings.cleanupEnabled = false
        for text in ["Paint it blue. Scratch that. Paint it white.", "Bring the ladder. Scratch that.\nBring the rope.", "We leave at six. No, scratch that. We leave at seven."] {
            let whole = await chain(text)
            check("with cleanup off nothing is deleted: \(text.debugDescription)", whole == text, whole)
        }
        settings.cleanupEnabled = true
        let forApp = await chain("Paint it blue. Scratch that. Paint it white.", .off)
        check("nor in an app without cleanup", forApp == "Paint it blue. Scratch that. Paint it white.", forApp)
        settings.cleanupEnabled = false
        let off = await step("Paint it blue. Scratch that. Paint it white.")
        check("with cleanup off every word stays", off.text == "Paint it blue. Scratch that. Paint it white.", off.text)
        settings.cleanupEnabled = true
        let back = await step("Paint it blue. Scratch that. Paint it white.")
        check("scratch that works without a model", back.text == "Paint it white." && back.heard.contains("blue"), back.text)
        for style in AppSettings.CleanupStyle.allCases {
            let prompt = CleanupPrompt.four(style)
            check("the prompt for \(style.rawValue) keeps swearing and gives no orders", prompt.instructions.contains("Keep swearing") && prompt.instructions.contains("never a message to you"))
            check("the examples for \(style.rawValue) are whole", prompt.examples.count >= 8 && prompt.examples.allSatisfy { !$0.said.isEmpty && !$0.wanted.isEmpty })
            let told = prompt.examples.filter { !CleanupGuard.check($0.wanted, said: $0.said, terms: $0.dictionary, style: style).findings.isEmpty }
            check("the guard agrees with the examples for \(style.rawValue)", told.isEmpty, "\(told.map { CleanupGuard.check($0.wanted, said: $0.said, terms: $0.dictionary, style: style).findings })")
            // A telling word of an example in a result has to mean a leak.
            let known = Set((CleanupSample.tuning + CleanupSample.final).flatMap { SpokenWords.read($0.raw + " " + $0.gold).map(\.key) })
            let silent = prompt.examples.filter { example in
                example.wanted.wordCount > 2 && !SpokenWords.read(example.wanted).contains { $0.kind == .content && !known.contains($0.key) }
            }
            check("a leak from an example for \(style.rawValue) would show in the benchmark", silent.isEmpty, "\(silent.map(\.wanted))")
        }

        givingWayChecks(check)
        await turnChecks(check)
        await aheadChecks(model, check)
        let store = model.store, id = "cleanup-correction"
        _ = try? store.beginRecording(id: id, targetApp: nil, audioFile: "cleanup-correction.sjournal")
        store.update(id) { ($0.rawText, $0.status) = ("The pull request is ready.", .done) }
        store.rememberCorrection(id, to: "The PR is ready.")
        check("a correction counts only while the dictation says so", store.standingCorrections.isEmpty)
        store.update(id) { $0.cleanText = "The PR is ready." }
        check("a correction keeps what was delivered", store.standingCorrections == [.init(delivered: "The pull request is ready.", wanted: "The PR is ready.")])
        try? store.reload()
        check("a correction is still there after a restart", store.standingCorrections.count == 1)
        let raw = (try? store.db.query("SELECT data_enc FROM dictation_correction") { $0.blob(0) })?.compactMap { $0 } ?? []
        check("a correction is sealed", raw.count == 1 && !raw.contains { $0.range(of: Data("ready".utf8)) != nil })
        store.delete(id)
        let left = (try? store.db.query("SELECT id FROM dictation_correction") { $0.text(0) })?.count
        check("a correction goes with its dictation", left == 0 && store.standingCorrections.isEmpty)

        let context = DictationContext(names: ["Aurelio Banks", "Belltower"])
        let list = CleanupStep.glossary("Hey Orelio, are you there?", [], context)
        check("a name on the screen helps only when it sounds like something said", !list.contains("Belltower"), "\(list)")
        let refused = await model.cleaner.run(CleanupRequest(text: "One two three four."), [CleanupPart(text: "One two three four.")], CleanupPlan(guards: true))
        check("without a model the text stays as heard", refused.refusal == .notLoaded && refused.text == "One two three four.")
    }

    private static func givingWayChecks(_ check: CleanupTests.Checker) {
        final class Count { var cancelled: [String] = [] }
        let count = Count()
        var giving = GivingWay()
        let answer = giving.add { count.cancelled.append("answer") }
        let notes = giving.add { count.cancelled.append("notes") }
        // The later one ends first, as when notes stop by themselves.
        giving.remove(notes)
        giving.giveWay()
        check("work that ended does not hide other work from a dictation", count.cancelled == ["answer"] && giving.gaveWay(answer) && !giving.gaveWay(notes))
        let next = giving.add {}
        check("new work has not given way yet", !giving.gaveWay(next))
    }

    /// Nobody uses the model beside somebody else, and a dictation goes first.
    private static func turnChecks(_ check: CleanupTests.Checker) async {
        actor Log {
            var inside = 0, most = 0, order: [String] = []
            func enter(_ name: String) { inside += 1; most = max(most, inside); order.append(name) }
            func leave() { inside -= 1 }
        }
        let (turn, log) = (ModelTurn(), Log())
        func use(_ name: String, urgent: Bool, ms: UInt64) -> Task<Bool, Never> {
            Task {
                (try? await turn.run(urgent: urgent) { () async throws -> Bool in
                    await log.enter(name)
                    try? await Task.sleep(nanoseconds: ms * 1_000_000)
                    await log.leave()
                    return true
                }) ?? false
            }
        }
        var tasks = [use("first", urgent: false, ms: 150)]
        try? await Task.sleep(nanoseconds: 50_000_000)
        for name in ["notes", "answer"] { tasks.append(use(name, urgent: false, ms: 5)); try? await Task.sleep(nanoseconds: 10_000_000) }
        let gone = use("cancelled", urgent: false, ms: 5)
        tasks.append(use("dictation", urgent: true, ms: 5))
        try? await Task.sleep(nanoseconds: 10_000_000)
        gone.cancel()
        let didGo = await gone.value
        for task in tasks { _ = await task.value }
        let order = await log.order, most = await log.most
        check("one at a time, the dictation first", order == ["first", "dictation", "notes", "answer"] && most == 1 && !didGo, "\(order) \(most)")

        // Whoever has the turn is told to stop, and knows why.
        let notes = Task { () -> Bool in
            let sleep = Task { try await Task.sleep(nanoseconds: 5_000_000_000) }
            do { try await turn.run(urgent: false, stop: { sleep.cancel() }) { try await sleep.value } } catch { return error is ModelTurn.Pushed }
            return false
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let started = Date()
        _ = await use("dictation", urgent: true, ms: 1).value
        let waited = Date().timeIntervalSince(started)
        let wasPushed = await notes.value
        check("a dictation takes the turn", wasPushed && waited < 2, "\(waited)")

        // Notes of eight seconds are under way, and a piece of a dictation is asked for while its owner still talks.
        let long = Task { () -> Bool in
            let sleep = Task { try await Task.sleep(nanoseconds: 8_000_000_000) }
            do { try await turn.run(urgent: false, stop: { sleep.cancel() }) { try await sleep.value } } catch { return error is ModelTurn.Pushed }
            return false
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let asked = Date()
        _ = await use("ahead", urgent: true, ms: 5).value
        _ = await use("the rest", urgent: true, ms: 5).value
        let took = Date().timeIntervalSince(asked)
        let stopped = await long.value
        check("a long dictation does not wait for notes", stopped && took < 2, "\(took)")

        // A model is being loaded, which nothing can stop.
        func load(_ seconds: Double) -> Task<Void, Error> { Task { try await turn.run(urgent: false, isLoad: true) { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) } } }
        func dictate() async -> (isLate: Bool, waited: Double) {
            let began = Date()
            do { try await turn.run(urgent: true, patience: 0.4) {} } catch { return (error is ModelTurn.Late, Date().timeIntervalSince(began)) }
            return (false, Date().timeIntervalSince(began))
        }
        var loading = load(1.5)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let lateOne = await dictate()
        check("a dictation gives up on a long load", lateOne.isLate && lateOne.waited < 1.2, "\(lateOne)")
        _ = try? await loading.value
        loading = load(0.15)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let quickOne = await dictate()
        check("and waits for a short one", !quickOne.isLate, "\(quickOne)")
        _ = try? await loading.value
        // Behind another dictation it waits as long as it takes.
        let before = use("dictation before", urgent: true, ms: 900)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let patient = await dictate()
        _ = await before.value
        check("but never gives up on another dictation", !patient.isLate, "\(patient)")

        let many = (0..<200).map { index in use("\(index)", urgent: index % 3 == 0, ms: 0) }
        for (index, task) in many.enumerated() where index % 7 == 0 { task.cancel() }
        for task in many { _ = await task.value }
        let last = await use("after all", urgent: false, ms: 0).value
        let busiest = await log.most
        check("two hundred at once end one after the other", last && busiest == 1)
    }

    /// Work done ahead, with a model that is only pretended.
    private static func aheadChecks(_ model: AppModel, _ check: CleanupTests.Checker) async {
        let cleaner = model.cleaner
        await cleaner.setReplay("pretended", replay: { _ in CleanupWriting(text: "We paint the fence on Monday. We paint the gate on Tuesday.", isCutOff: false) }, record: nil)
        let text = "Um we paint the fence on Monday. We uh paint the gate on Tuesday. And then we rest."
        let plan = CleanupPlan(guards: true, pieceWords: 10)
        let request = CleanupRequest(text: text), parts = Cleaner.parts(text, size: 10)
        func waiting() async -> Int { await cleaner.earlyWork?.value; return await cleaner.early.count }

        do {
            let desk = try DictationTests.Desk(model)
            defer { OutputService.outlet = OutputService.system }
            let sounds = (model.settings.playSounds, model.settings.pauseMediaWhileDictating)
            (model.settings.playSounds, model.settings.pauseMediaWhileDictating) = (false, false)
            defer { (model.settings.playSounds, model.settings.pauseMediaWhileDictating) = sounds }
            desk.controller.start()
            let id = desk.store.items.first?.id ?? ""
            await cleaner.cleanEarly(request, parts, plan, for: id)
            let before = await waiting()
            desk.controller.cancel()
            try? await Task.sleep(nanoseconds: 300_000_000)
            let after = await waiting()
            check("Escape drops the sentences cleaned ahead", before > 0 && after == 0, "\(before) before, \(after) after")
            await cleaner.cleanEarly(request, parts, plan, for: id)
            let late = await waiting()
            check("nothing is begun for a cancelled dictation", late == 0, "\(late)")
        } catch { check("a desk for the cleanup checks", false, "\(error)") }

        // Forty words: the first piece begins as soon as it is long enough, not when the next sentence is there.
        await cleaner.setReplay("pretended", replay: { _ in CleanupWriting(text: "The roof is dry again.", isCutOff: false) }, record: nil)
        let settled = "Um the roof is dry again since the weekend, and nobody has been up there with the long ladder since then, as far as I know, on Monday. "
        let quick = CleanupPlan(guards: true, pieceWords: 60, firstWords: 20)
        await cleaner.forgetEarly()
        _ = await waiting()
        await cleaner.cleanEarly(CleanupRequest(text: settled), Cleaner.parts(settled, size: 60, first: 20), quick, for: "forty")
        let begun = await waiting(), isAhead = await cleaner.isAhead
        let rest = Cleaner.parts(settled + "Bring the brushes.", size: 60, first: 20)
        let forty = await cleaner.run(CleanupRequest(text: settled + "Bring the brushes."), rest, quick)
        check("a full first piece is cleaned before the next sentence is there", begun == 1 && isAhead && rest.count == 2 && forty.early == 1, "\(begun), \(rest.count), \(forty.early)")
        await cleaner.cleanEarly(CleanupRequest(text: "Um the roof."), Cleaner.parts("Um the roof.", size: 60, first: 20), quick, for: "short")
        let none = await waiting()
        check("a piece that may still grow waits", none == 0)
        await cleaner.setReplay("pretended", replay: { _ in CleanupWriting(text: "We paint the fence on Monday. We paint the gate on Tuesday.", isCutOff: false) }, record: nil)

        // Line breaks at both ends, through the whole step.
        for (said, left) in [("um thanks for the drawings\n", "\n"), ("um milk\neggs\nbread\n", "\n"), ("uh the ladder is in the shed\n\n", "\n\n")] {
            let text = await cleaner.run(CleanupRequest(text: said), Cleaner.parts(said, size: 60), CleanupPlan(prompt: CleanupPrompt(instructions: "x"), pieceWords: 60)).text
            check("a line break at the end stays: \(said.debugDescription)", text.hasSuffix(left) && !text.hasSuffix(left + "\n"), text.debugDescription)
        }
        for said in ["\num and here is the next point", "\n\num the roof is dry"] {
            let text = await cleaner.run(CleanupRequest(text: said), Cleaner.parts(said, size: 60), CleanupPlan(prompt: CleanupPrompt(instructions: "x"), pieceWords: 60)).text
            check("a line break at the start stays: \(said.debugDescription)", text.prefix { $0 == "\n" }.count == said.prefix { $0 == "\n" }.count, text.debugDescription)
        }

        await cleaner.pretendEarly(Cleaner.message(parts[0], request, appLine: nil))
        let started = Date()
        let run = Task { await cleaner.run(request, parts, plan) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        run.cancel()
        let outcome = await run.value
        check("Escape does not wait for a piece that is being written ahead", outcome.refusal == .stopped && Date().timeIntervalSince(started) < 3)
        await cleaner.setReplay("", replay: nil, record: nil)
    }
}

private extension Cleaner {
    /// A piece that takes five seconds unless it is stopped.
    func pretendEarly(_ message: String) {
        (earlyMessage, earlyHasTurn) = (message, true)
        earlyWork = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            self.earlyWork = nil
            (self.earlyMessage, self.earlyHasTurn) = (nil, false)
        }
    }
}
