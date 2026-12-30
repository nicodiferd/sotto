import Foundation

/// `--selftest --bench cleanup-speed [--style rewrite] [--rounds 3]`, in a Release build
/// with nothing else running: the wait for the cleanup after the
/// text was heard, for 5, 15, 40 and 150 words, 3.0 beside 4.0. The arms take
/// turns, so that a busy moment hits both.
@MainActor
enum CleanupSpeed {
    enum Arm: String, CaseIterable {
        case three = "3.0"
        case four = "4.0"
        /// Finished sentences were cleaned while the owner still talked.
        case early = "4.0 while talking"
    }

    /// Eight texts of about this many words each, cut from the tuning dictations.
    static func texts(_ words: Int) -> [String] {
        let all = CleanupSample.tuning.filter { !["break", "again", "command"].contains($0.category) }.map(\.raw)
        if words <= 15 { return Array(all.filter { abs($0.wordCount - words) <= max(2, words / 6) }.prefix(8)) }
        let sentences = all.flatMap { CleanupPieces.sentences($0 + " ") }.filter { ".?!".contains($0.trimmingCharacters(in: .whitespaces).last ?? " ") }
        var result: [String] = []
        var index = 0
        while result.count < 8 {
            var text = ""
            while text.wordCount < words * 9 / 10 {
                text += sentences[index % sentences.count]
                index += 7
            }
            result.append(text.trimmingCharacters(in: .whitespaces))
        }
        return result
    }

    /// What needs the model to be checked: work done ahead gives the same text,
    /// and the background version gives way to a dictation.
    static func liveChecks(_ model: AppModel, _ check: (String, Bool, String) -> Void) async {
        await model.loadPolishModel()
        guard model.models.polish == .ready else { return check("polish model loads", false, "") }
        let cleaner = model.cleaner
        let plan = CleanupStep.plan(model.settings, DictationContext())
        let text = texts(150)[0]
        let sentences = CleanupPieces.sentences(text)
        let request = CleanupRequest(text: text)
        func parts(_ text: String) -> [CleanupPart] { Cleaner.parts(text, size: plan.pieceWords, first: plan.firstWords) }

        await cleaner.forgetEarly()
        let whole = await cleaner.run(request, parts(text), plan)
        // The sentences arrive one by one, as while somebody talks.
        for count in 1...sentences.count {
            await cleaner.cleanEarly(request, parts(sentences.prefix(count).joined()), plan, for: "speed")
            await cleaner.earlyWork?.value
        }
        let ahead = await cleaner.run(request, parts(text), plan)
        check("cleaned while talking is the same text", ahead.text == whole.text && ahead.early >= parts(text).count - 1, "\(ahead.early) of \(ahead.pieces) pieces were done")

        let changed = text.replacingOccurrences(of: sentences[0], with: "Something else was said first. ")
        await cleaner.cleanEarly(request, parts(text), plan, for: "speed")
        await cleaner.earlyWork?.value
        let other = await cleaner.run(CleanupRequest(text: changed), parts(changed), plan)
        check("work for a text that changed is not used", other.text.contains("Something else was said first"), "\(other.early) early")

        let short = CleanupRequest(text: "um so the the plan is uh fine")
        let started = Date()
        _ = await cleaner.run(short, parts(short.text), plan)
        let alone = Date().timeIntervalSince(started)
        let behind = Task { try await cleaner.cleanAgain(request, parts(text), plan) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let pressed = Date()
        let mine = await cleaner.run(short, parts(short.text), plan)
        let waited = Date().timeIntervalSince(pressed)
        var gaveWay = false
        do { _ = try await behind.value } catch { gaveWay = error is Cleaner.GaveWay }
        check("a second version in the background gives way", gaveWay && mine.refusal == nil && waited < alone + 1, String(format: "%.2f s alone, %.2f s", alone, waited))
        let again = try? await cleaner.cleanAgain(request, parts(text), plan)
        check("and comes back when asked again", again?.text == whole.text, "")

        // Two answers at once, as with a question while notes are written.
        let one = Task { try await cleaner.stream(instructions: "You count.", prompt: "Count to 900 in words.", maxTokens: 2_000, timeout: 60) { _ in } }
        let two = Task { try await cleaner.stream(instructions: "You count.", prompt: "Count to 800 in words.", maxTokens: 2_000, timeout: 60) { _ in } }
        try? await Task.sleep(nanoseconds: 600_000_000)
        _ = await cleaner.run(short, parts(short.text), plan)
        var ended = 0
        for task in [one, two] { do { try await task.value } catch { if error is Cleaner.GaveWay { ended += 1 } } }
        check("a dictation interrupts every answer being written", ended == 2, "\(ended) of 2")

        // Meeting notes are being written when a long dictation is spoken (review F8, F13).
        await cleaner.forgetEarly()
        let alone2 = Date()
        _ = await cleaner.run(request, parts(text), plan)
        let whole2 = Date().timeIntervalSince(alone2)
        let notes = Task { try await cleaner.respond(instructions: "You write long lists.", prompt: "Write the numbers from 1 to 400 in words, one per line.", maxTokens: 900, timeout: 60) }
        try? await Task.sleep(nanoseconds: 700_000_000)
        await cleaner.cleanEarly(request, parts(text), plan, for: "behind-notes")
        try? await Task.sleep(nanoseconds: 100_000_000)
        let up = Date()
        let behindNotes = await cleaner.run(request, parts(text), plan)
        let held = Date().timeIntervalSince(up)
        check("a long dictation behind notes takes the model", behindNotes.refusal == nil && held < whole2 + 1, String(format: "%.2f s alone, %.2f s with notes", whole2, held))
        let written = try? await notes.value
        check("and the notes are written afterwards", written?.isEmpty == false, "")

        let long = CleanupSample.joined(CleanupSample.tuning, words: 600, id: "stop")
        let stopped = Task { await cleaner.run(CleanupRequest(text: long.raw), parts(long.raw), plan) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let escape = Date()
        stopped.cancel()
        let outcome = await stopped.value
        check("Escape stops the cleanup at once", outcome.refusal == .stopped && Date().timeIntervalSince(escape) < 1, "\(Date().timeIntervalSince(escape))")
    }

    /// `--bench cleanup-stress [--rounds 30]`: everything that may ask the model at the
    /// same moment, over and over, with cancels in between. It is right when the
    /// process is still there at the end and every dictation came out the same.
    static func stress(_ model: AppModel, _ check: (String, Bool, String) -> Void) async {
        let rounds = SelfTest.argument(after: "--rounds").flatMap(Int.init) ?? 30
        // Loading reads the prompt ahead by itself: begin right behind it.
        await model.loadPolishModel()
        guard model.models.polish == .ready else { return check("polish model loads", false, "") }
        let cleaner = model.cleaner
        let texts = CleanupSample.tuning.filter { (6...25).contains($0.raw.wordCount) }.map(\.raw)
        var first: [String: String] = [:]
        var (wrong, answers, slowest) = (0, 0, 0.0)
        for round in 0..<rounds {
            let style: AppSettings.CleanupStyle = round % 2 == 0 ? .rewrite : .tidy
            model.settings.cleanupStyle = style
            let plan = CleanupStep.plan(model.settings, DictationContext())
            // Read again, as after a change of the model.
            if round % 5 == 0 { await cleaner.forgetWarm() }
            CleanupStep.getReady(model.settings, model.models, cleaner)
            let answer = Task { try await cleaner.stream(instructions: "You count.", prompt: "Count to 300 in words.", maxTokens: 400, timeout: 20) { _ in } }
            let notes = Task { try await cleaner.respond(instructions: "You answer in one word.", prompt: "Name a color.", maxTokens: 12, timeout: 20) }
            let long = texts[(round * 3) % texts.count] + " " + CleanupSample.tuning.last!.raw
            await cleaner.cleanEarly(CleanupRequest(text: long, style: style), Cleaner.parts(long, size: 25), plan, for: "stress-\(round)")
            try? await Task.sleep(nanoseconds: UInt64(round * 17 % 90) * 1_000_000)
            if round % 4 == 1 { answer.cancel() }
            let text = texts[round % 6]
            let started = Date()
            let outcome = await cleaner.run(CleanupRequest(text: text, style: style), Cleaner.parts(text, size: plan.pieceWords, first: plan.firstWords), plan)
            slowest = max(slowest, Date().timeIntervalSince(started))
            let key = style.rawValue + text
            if outcome.refusal != nil || first[key].map({ $0 != outcome.text }) == true { wrong += 1 }
            first[key] = outcome.text
            if (try? await notes.value).map({ !$0.isEmpty }) == true { answers += 1 }
            _ = try? await answer.value
            await cleaner.forgetEarly("stress-\(round)")
        }
        check("the model survives everything at once", wrong == 0, "\(rounds) rounds, \(wrong) wrong, slowest dictation \(String(format: "%.2f", slowest)) s")
        check("what gave way was finished afterwards", answers == rounds, "\(answers) of \(rounds)")
    }

    /// `--bench cleanup-load [--stage load|unload|change] [--rounds 10]`, with
    /// 20 GB of memory free: a model comes, goes or is changed, as after a call or in Settings,
    /// while dictations, pieces ahead and questions about names go on. Prints every round.
    /// The process has to survive, and no dictation may wait long for a load.
    static func loadStress(_ model: AppModel, _ check: (String, Bool, String) -> Void) async {
        let rounds = SelfTest.argument(after: "--rounds").flatMap(Int.init) ?? 10
        let stage = SelfTest.argument(after: "--stage") ?? "unload"
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/sotto-eval/models").path
        let everyday = "mlx-community/Qwen3.5-4B-MLX-4bit"
        let (big, small) = (folder + "/gemma-4-26b-a4b-it-4bit", folder + "/gemma-4-e4b-it-4bit")
        func say(_ text: String) { print(text); fflush(stdout) }
        await model.loadPolishModel()
        guard model.models.polish == .ready else { return check("polish model loads", false, "") }
        let (cleaner, own) = (model.cleaner, Cleaner())
        let plan = CleanupStep.plan(model.settings, DictationContext())
        let texts = CleanupSample.tuning.filter { (8...30).contains($0.raw.wordCount) && $0.category != "clean" }.map(\.raw)
        actor Progress {
            var step = "waiting", isDone = false, took = 0.0, problem: String?
            func now(_ text: String) { step = text }
            func finish(_ seconds: Double, _ error: String?) { (isDone, took, problem) = (true, seconds, error) }
        }
        var known: [String: String] = [:]
        var waits: [Double] = [], loads: [Double] = []
        var (asHeard, wrong, stuck, failed, count) = (0, 0, 0, 0, 0)
        for round in 0..<rounds {
            let progress = Progress()
            let began = Date()
            let job = Task {
                do {
                    if stage == "change" {
                        await progress.now("loading the other cleanup model")
                        try await cleaner.prepare(modelID: small) { _ in }
                        await progress.now("loading the first cleanup model again")
                        try await cleaner.prepare(modelID: everyday) { _ in }
                        await progress.finish(Date().timeIntervalSince(began), nil)
                    } else {
                        if await own.container != nil { await progress.now("unloading"); await own.unload() }
                        await progress.now("loading the 26B")
                        try await own.prepare(modelID: big) { _ in }
                        let took = Date().timeIntervalSince(began)
                        if stage == "unload" {
                            await progress.now("writing with the 26B")
                            // Every second time it goes in the middle of writing.
                            let notes = Task { try? await own.respond(instructions: "You count.", prompt: "Count to 20 in words.", maxTokens: 40, timeout: 20) }
                            if round % 2 == 0 { _ = await notes.value } else { try? await Task.sleep(nanoseconds: 200_000_000) }
                            await progress.now("unloading")
                            await own.unload()
                            notes.cancel()
                            _ = await notes.value
                        }
                        await progress.finish(took, nil)
                    }
                } catch { await progress.finish(Date().timeIntervalSince(began), "\(error)") }
            }
            var mine: [Double] = [], heard = 0
            // Ten dictations at least, and as long as the load takes, but never more than a minute and a half.
            while true {
                let isOver = await progress.isDone
                if isOver, mine.count >= 10 { break }
                if Date().timeIntervalSince(began) > 90 { stuck += 1; break }
                let isLong = count % 3 == 2
                let said = isLong ? [0, 3, 5, 1].map { texts[(count + $0) % 7] }.joined(separator: " ") : texts[count % 7]
                count += 1
                var plan = plan
                if !isLong { plan.firstWords = nil }
                let parts = Cleaner.parts(said, size: plan.pieceWords, first: plan.firstWords)
                if isLong { await cleaner.cleanEarly(CleanupRequest(text: said), parts, plan, for: "load-\(count)") }
                let question = count % 4 == 1 ? Task { try? await cleaner.lean(instructions: "Answer A or B.", prompt: "Is it a name? A: yes, B: no.", from: "A", to: "B") } : nil
                // Somebody speaks for a while and looks at the text.
                try? await Task.sleep(nanoseconds: UInt64(150 + count * 137 % 600) * 1_000_000)
                let pressed = Date()
                let outcome = await cleaner.run(CleanupRequest(text: said), parts, plan)
                mine.append(Date().timeIntervalSince(pressed))
                if outcome.refusal != nil {
                    heard += 1
                    if outcome.text != said { wrong += 1 }
                } else if stage != "change" {
                    if let before = known[said], before != outcome.text { wrong += 1 }
                    known[said] = outcome.text
                }
                _ = await question?.value
                await cleaner.forgetEarly("load-\(count)")
            }
            let (step, isDone, took, problem) = (await progress.step, await progress.isDone, await progress.took, await progress.problem)
            if isDone, problem == nil { loads.append(took) } else { failed += 1 }
            let sorted = mine.sorted()
            say(String(format: "round %d: %@ after %.1f s, the load held the turn %.1f s; %d dictations, wait median %.2f s, longest %.2f s, %d as heard%@", round + 1, isDone ? "ready" : "STUCK at \(step)",
                isDone ? took : Date().timeIntervalSince(began), stage == "change" ? await cleaner.loadTurn : await own.loadTurn, mine.count, sorted[sorted.count / 2], sorted.last ?? 0, heard, problem.map { ", " + $0 } ?? ""))
            waits += mine
            asHeard += heard
            if !isDone { job.cancel(); break }
        }
        let all = waits.sorted()
        say(String(format: "%@: %d rounds, %d dictations, wait median %.2f s, slowest tenth %.2f s, longest %.2f s, %d as heard", stage, rounds, all.count,
            all[all.count / 2], all[all.count * 9 / 10], all.last ?? 0, asHeard))
        check("models come and go while dictations go on", wrong == 0 && failed == 0 && stuck == 0, "\(wrong) wrong, \(failed) loads failed, \(stuck) stuck")
        // Two seconds for the load, and the time to write the longest of these texts.
        check("no dictation waits long for a load", (all.last ?? 0) < 4, "")
    }

    static func run(_ model: AppModel) async -> Bool {
        let settings = model.settings
        if SelfTest.argument(after: "--style") == "rewrite" { settings.cleanupStyle = .rewrite }
        if let id = SelfTest.argument(after: "--model") { settings.polishModelID = id }
        await model.loadPolishModel()
        guard model.models.polish == .ready else { return false }
        let cleaner = model.cleaner
        let plan = CleanupStep.plan(settings, DictationContext())
        guard !plan.isThree else { return false }
        if let prompt = plan.prompt { await cleaner.warmPrompt(prompt) }
        let rounds = SelfTest.argument(after: "--rounds").flatMap(Int.init) ?? 3
        var skipped = 0
        let arms = Arm.allCases.filter { $0 != .early || !CommandLine.arguments.contains("--no-early") }
        print("\(settings.cleanupStyle.rawValue), \(settings.polishModelID), \(rounds) rounds of 8 texts per length, seconds: median / slowest tenth")
        let lengths = SelfTest.argument(after: "--words").map { $0.split(separator: ",").compactMap { Int($0) } } ?? [5, 15, 40, 150]
        let pause = SelfTest.argument(after: "--pause").flatMap(Double.init) ?? 0.3
        let glossary = CommandLine.arguments.contains("--directory") ? ["Kedi (a person's name)", "Grafana"] : []
        for words in lengths {
            let texts = Array(texts(words).prefix(SelfTest.argument(after: "--texts").flatMap(Int.init) ?? 8))
            var spent: (total: Double, preparing: Double, reading: Double, model: Double, count: Double) = (0, 0, 0, 0, 0)
            var times: [Arm: [Double]] = [:]
            for round in 0..<rounds {
                for text in texts {
                    for arm in round % 2 == 0 ? arms : arms.reversed() {
                        let request = CleanupRequest(text: text, glossary: glossary, style: settings.cleanupStyle)
                        var plan = plan
                        if arm != .early { plan.firstWords = nil }
                        var parts = Cleaner.parts(text, size: plan.pieceWords, first: plan.firstWords)
                        for index in parts.indices { parts[index].glossary = glossary }
                        await cleaner.forgetEarly()
                        if arm == .early {
                            // As in the app: only sentences that ended some five seconds before the key went up.
                            var (settled, left) = ("", text.wordCount)
                            for sentence in CleanupPieces.sentences(text) {
                                left -= sentence.wordCount
                                if left < 14 { break }
                                settled += sentence
                            }
                            var ready = Cleaner.parts(settled, size: plan.pieceWords, first: plan.firstWords)
                            for index in ready.indices { ready[index].glossary = glossary }
                            if !ready.isEmpty { await cleaner.cleanEarly(request, ready, plan, for: "speed") }
                            if !(await cleaner.isAhead) {
                                parts = Cleaner.parts(text, size: plan.pieceWords)
                                for index in parts.indices { parts[index].glossary = glossary }
                            }
                            await cleaner.earlyWork?.value
                        }
                        // Nobody dictates without a pause: the graphics cores rest in between.
                        try? await Task.sleep(nanoseconds: UInt64(pause * 1e9))
                        let started = Date()
                        if arm == .three {
                            _ = await cleaner.clean(request)
                        } else {
                            let outcome = await cleaner.run(request, parts, plan)
                            if arm == .four {
                                if outcome.wasSkipped { skipped += 1 }
                                spent = (spent.total + Date().timeIntervalSince(started), spent.preparing + outcome.preparing, spent.reading + outcome.reading, spent.model + outcome.seconds, spent.count + 1)
                            }
                        }
                        times[arm, default: []].append(Date().timeIntervalSince(started))
                    }
                }
            }
            let row = arms.map { arm -> String in
                let sorted = (times[arm] ?? []).sorted()
                return String(format: "%@ %.2f / %.2f", arm.rawValue, sorted[sorted.count / 2], sorted[min(sorted.count - 1, sorted.count * 9 / 10)])
            }
            print("\(words) words (\(texts.count) texts): \(row.joined(separator: ", "))")
            let n = max(spent.count, 1) / 1_000
            print(String(format: "  4.0 on average, ms: preparing %.0f, then until the first word %.0f, writing %.0f, turn and checks %.0f",
                spent.preparing / n, (spent.reading - spent.preparing) / n, (spent.model - spent.reading) / n, (spent.total - spent.model) / n))
            fflush(stdout)
        }
        await cleaner.forgetEarly()
        print("the model was not needed for \(skipped) of the 4.0 runs")
        return true
    }
}
