import Foundation
import SwiftUI

/// `--selftest --only personal`. Needs nothing from other sections, and leaves
/// the settings and the store as it found them. Everything in here is made up.
@MainActor
enum PersonalTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let settings = model.settings
        let saved = (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled)
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled) = (false, false, false, false)
        defer {
            (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = saved
            OutputService.outlet = OutputService.system
            settings.reset(.appChoices)
            settings.reset(.learnsFromOthers)
            for feature in Feature.personalFeatures { settings.setOn(feature, feature.isOnByDefault) }
        }
        chained(check)
        names(check)
        await projects(model, check)
        listening(check)
        await learning(model, check)
        meetingNames(check)
        profiles(check)
        await perApp(model, check)
        snippets(check)
        await snippetsInUse(model, check)
        about(check)
        teaching(model, check)
        undo(model, check)
        storage(model, check)
        await allOff(model, check)
        await PersonalReviewTests.run(model, check: check)
    }

    /// One Directory rule may feed another, as in 0.3.0.
    private static func chained(_ check: SafetyTests.Check) {
        /// Every rule in turn on the text as already changed, the longest first: what 0.3.0 did.
        func three(_ terms: [VocabularyTerm], _ text: String) -> String {
            let rules = terms.flatMap { term in
                (term.aliases + (term.fixCase && term.text != term.text.lowercased() ? [term.text] : [])).map { (spelling: $0, term: term) }
            }.sorted { $0.spelling.count > $1.spelling.count }
            return rules.reduce(text) { text, rule in
                var one = VocabularyTerm(text: rule.term.text, aliases: [rule.spelling])
                one.fixCase = false
                return VocabularyText.apply([one], to: text)
            }
        }
        let terms = [
            VocabularyTerm(text: "kedi app", aliases: ["ketty app"]), VocabularyTerm(text: "Kedi", fixCase: true),
            VocabularyTerm(text: "cloud bot", aliases: ["claude robot"]), VocabularyTerm(text: "clawdbot", aliases: ["cloud bot"]),
        ]
        let got = ["open the ketty app", "ask the claude robot", "nothing here"].map { VocabularyText.apply(terms, to: $0) }
        check("a Directory rule still works on what another one wrote",
            got == ["open the Kedi app", "ask the clawdbot", "nothing here"] && got[0] == three(terms, "open the ketty app") && got[1] == three(terms, "ask the claude robot"), "\(got)")
    }

    // MARK: The project

    /// A made-up project, as `ProjectReader` hands it over.
    static let greenhouse = ProjectWords(
        project: "zadarma-greenhouse", branch: "fix/quillon-timer", listen: ["Zadarma", "Quillon", "Tresorit"],
        types: ["DictationController", "SeedTray", "WaterPlan", "MeetingNotes", "HTTPServer", "Store", "PumpRelayDriver", "seedTray", "ZadarmaBridge"],
        files: ["index.ts", "SeedTray.swift", "water-plan.py", "package.json", "README.md", "seed_tray.swift", "config.yml", "Makefile"],
        prose: "Read the meeting notes first. The water plan runs at night.")

    private static func names(_ check: SafetyTests.Check) {
        check("names are taken apart",
            ProjectWords.parts("HTTPServer_v2") == ["http", "server", "v", "2"] && ProjectWords.parts("seed-tray") == ["seed", "tray"]
                && ProjectWords.parts("MLXSwiftLM") == ["mlx", "swift", "lm"], "\(ProjectWords.parts("HTTPServer_v2"))")
        let cases: [(String, String)] = [
            ("rename the dictation controller please", "rename the DictationController please"),
            ("open index dot t s and look", "open index.ts and look"),
            ("open index dot ts", "open index.ts"),
            ("what does index.ts do", "what does index.ts do"),
            ("the pump relay driver's timeout", "the pump relay driver's timeout"),
            ("the pump relay driver class and its timeout", "the PumpRelayDriver class and its timeout"),
            ("fix water plan dot p y", "fix water-plan.py"),
            ("edit config dot yaml", "edit config.yml"),
            ("change package dot json.", "change package.json."),
            ("use the http server here", "use the http server here"),
            ("edit http server.", "edit http server."), ("the zadarma bridge is down", "the ZadarmaBridge is down"),
            ("dictationcontroller is slow", "dictationcontroller is slow"),
            // The project writes "meeting notes" as plain words itself.
            ("send me the meeting notes", "send me the meeting notes"),
            ("the meeting notes class is too long", "the MeetingNotes class is too long"),
            // One plain word, an article, a full stop in between.
            ("go to the store", "go to the store"),
            ("we need a dictation controller", "we need a dictation controller"),
            ("stop the dictation. controller first", "stop the dictation. controller first"),
            // A type and another type that sound the same.
            ("look at the seed tray", "look at the seed tray"),
            ("dictation controllers are hard", "dictation controllers are hard"),
            ("say it at the dot", "say it at the dot"), ("", ""),
        ]
        for (said, wanted) in cases {
            let got = greenhouse.apply(to: said).text
            check("project name in \u{201C}\(said)\u{201D}", got == wanted, got)
        }
        check("two files that sound the same stay as said", greenhouse.apply(to: "open seed tray dot swift").text == "open seed tray dot swift", greenhouse.apply(to: "open seed tray dot swift").text)
        check("what was put in is known", greenhouse.apply(to: "rename the dictation controller.").kept == ["DictationController"], "")
    }

    /// A small git project on disk.
    static func makeProject(_ folder: URL, name: String, files: [String: String], subjects: [String]) throws -> URL {
        let root = folder.appendingPathComponent(name, isDirectory: true)
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        func git(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path, "-c", "user.name=Robin", "-c", "user.email=robin@example.com", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + arguments
            process.environment = ["HOME": folder.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw SottoError.message("git \(arguments.first ?? "") failed") }
        }
        try git(["init", "-q", "-b", "main"])
        try git(["add", "."])
        for (index, subject) in subjects.enumerated() { try git(["commit", "-q", "--allow-empty"] + (index == 0 ? [] : []) + ["-m", subject]) }
        return root
    }

    private static func projects(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        let folder = Paths.root.appendingPathComponent("made-up", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        guard ProjectReader.hasGit, let one = try? makeProject(
            folder, name: "zadarma-greenhouse",
            files: [
                "README.md": "# Zadarma greenhouse\n\nRead the meeting notes first.\n\n## Tresorit backups\n", "src/index.ts": "export class PumpRelayDriver {}\n",
                "src/SeedTray.swift": "import Foundation\nfinal class SeedTray {}\nstruct MeetingNotes {}\n    enum QuillonTimer { case on }\n", ".env": "SECRET=nothing",
            ], subjects: ["Add the Quillon timer", "Quillon timer waits for the pump"]),
            let two = try? makeProject(folder, name: "web", files: ["main.py": "class FerryTimetable: pass\n"], subjects: ["Ferry timetable"])
        else { return check("a made-up project", false, "") }
        let repos = ProjectReader.repos(in: [folder])
        check("projects are found", Set(repos.map(\.name)) == ["zadarma-greenhouse", "web"], "\(repos.map(\.name))")
        guard let green = repos.first(where: { $0.name == "zadarma-greenhouse" }), let web = repos.first(where: { $0.name == "web" }) else { return }
        // A second checkout somewhere else belongs to the same project.
        let away = Paths.root.appendingPathComponent("away/quiet-branch")
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", one.path, "worktree", "add", "-q", "-b", "quiet", away.path]
        git.standardError = FileHandle.nullDevice
        try? git.run()
        git.waitUntilExit()
        let other = ProjectReader.repos(in: [folder]).first { $0.folder == "quiet-branch" }
        check("other checkouts of a project are found where they are", other?.name == "zadarma-greenhouse" && other.flatMap(ProjectReader.branch) == "quiet", other?.root.path ?? "none")
        try? FileManager.default.removeItem(at: away.deletingLastPathComponent())
        let words = await ProjectReader.words(ProjectReader.read(green))
        check("a project's unusual words are found",
            ["zadarma", "quillon", "tresorit"].allSatisfy { key in words.listen.contains { $0.lowercased() == key } }
                && !words.listen.contains { ["greenhouse", "timer", "meeting", "read", "secret"].contains($0.lowercased()) }, "\(words.listen)")
        check("its files and types are read", words.apply(to: "the pump relay driver class and index dot ts").text == "the PumpRelayDriver class and index.ts" && words.branch == "main", "")
        check("words it uses itself stay words", words.apply(to: "read the meeting notes").text == "read the meeting notes", "")

        func named(_ title: String?, _ kind: AppKind) -> String? {
            ProjectReader.named(in: DictationContext(windowTitle: title, appKind: kind), repos, isEveryday: English.isEveryday)?.name
        }
        check("a window title names the project",
            named("zadarma-greenhouse: claude", .terminal) == "zadarma-greenhouse" && named("SeedTray.swift \u{2014} web", .code) == "web"
                && named("robin@mac: \(one.path)/src", .terminal) == "zadarma-greenhouse", "")
        check("a file that is open says it too", ProjectReader.named(
            in: DictationContext(windowTitle: "index.ts", appKind: .code, document: "file://" + one.path + "/src/index.ts"), repos, isEveryday: English.isEveryday)?.name == "zadarma-greenhouse", "")
        check("and other titles do not",
            named("zadarma-greenhouse-old", .terminal) == nil && named("The web in 2026", .browser) == nil && named("web", .chat) == nil && named(nil, .code) == nil, "")

        // The one of the moment.
        let before = settings.projectsFolderPath
        settings.projectsFolderPath = folder.path
        defer {
            settings.projectsFolderPath = before
            model.store.personal.setProjectChoice("")
        }
        let context = ProjectContext(settings: settings, personal: model.store.personal)
        var changes = 0
        context.onChange = { changes += 1 }
        context.refresh(force: true)
        await context.settle()
        let first = context.current?.name
        let title = DictationContext(windowTitle: "zadarma-greenhouse", appKind: .terminal)
        _ = context.words(for: title)
        await context.settle()
        check("the window in front decides", context.words(for: title)?.project == "zadarma-greenhouse", "\(first ?? "none") before")
        check("without a name it stays there", context.words(for: DictationContext(appKind: .chat))?.project == "zadarma-greenhouse", "")
        context.choice = .fixed(web.root.path)
        await context.settle()
        check("a fixed project stays whatever the title says", context.words(for: title)?.project == "web" && context.title == "web", "\(two.path == web.root.path)")
        context.choice = .off
        check("off forgets everything", context.words(for: title) == nil && context.words == nil && context.current == nil && changes >= 2, "\(changes)")
        context.choice = .automatic
        settings.setOn(.projectWords, false)
        context.refresh(force: true)
        await context.settle()
        check("with the switch off nothing is looked at", context.repos.isEmpty && context.words(for: title) == nil, "")
        settings.setOn(.projectWords, true)
    }

    // MARK: Listening

    private static func listening(_ check: SafetyTests.Check) {
        let now = Date()
        func days(_ count: Double) -> Date { now.addingTimeInterval(-count * 86_400) }
        var use = WordUse()
        use.add(at: days(30))
        use.add(at: now)
        check("a use from a month ago counts half", abs(use.weight(at: now) - 1.5) < 0.01 && use.said == 2, "\(use.weight(at: now))")
        var backwards = WordUse()
        backwards.add(at: now)
        backwards.add(at: days(30))
        check("the order of counting does not matter", abs(backwards.weight(at: now) - 1.5) < 0.01 && backwards.last == now, "")

        func term(_ text: String, _ source: VocabularyTerm.Source = .conversations, age: Double = 400) -> VocabularyTerm {
            var term = VocabularyTerm(text: text, source: source)
            term.createdAt = days(age)
            return term
        }
        let old = (0..<300).map { term("Oldword\($0)", .manual) }
        let person = term("Ilse", .meetings, age: 100)
        var pinned = term("Tresorit")
        pinned.pinned = true
        let fresh = term("Quillon", .manual, age: 0)
        let known = term("Zadarma")
        let all = old + [person, pinned, fresh, known]
        var uses = [person.id: WordUse()]
        for day in 0..<5 { uses[person.id]!.add(at: days(Double(day))) }
        let before = Listening.asBefore(all).prefix(250)
        let plan = Listening.plan(terms: all, uses: uses, project: ["Zadarma", "Pumpernel"], limit: 250, now: now)
        check("3.0 left out a person said every day", !before.contains { $0.text == "Ilse" }, "")
        check("words that are used, pinned, new or in the project get a place",
            ["Ilse", "Tresorit", "Quillon", "Zadarma", "Pumpernel"].allSatisfy { text in plan.terms.contains { $0.text == text } } && plan.terms.count == 250, "\(plan.terms.count)")
        check("the Directory says which word waits",
            plan.states[person.id] == .listening && plan.states.values.filter { $0 == .waiting }.count == all.count - 249 && plan.states.count == all.count, "")
        check("a big project does not take over",
            Listening.plan(terms: all, uses: [:], project: (0..<400).map { "Extra\($0)" }, limit: 250, now: now).terms.filter { $0.text.hasPrefix("Extra") }.count == 83, "")

        let kedi = term("Kedi")
        let terms = [kedi, person]
        func undone(_ before: String, _ after: String, _ heard: String) -> [String] {
            Listening.undone(before: before, after: after, heard: heard, terms: terms).map { $0.term.text + "<" + $0.form }
        }
        check("a word changed back to what was heard was wrong",
            undone("We are Kedi to go.", "We are ready to go.", "we are ready to go") == ["Kedi<ready"], "\(undone("We are Kedi to go.", "We are ready to go.", "we are ready to go"))")
        check("other changes are no complaint",
            undone("Ship Kedi now.", "Ship it now.", "ship keti now").isEmpty && undone("Ship Kedi now.", "Ship Kedi tomorrow.", "ship keti now").isEmpty
                && undone("Ask Ilse about it.", "Ask Bram about it.", "ask ilse about it").isEmpty, "")
    }

    private static func learning(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        let (store, personal) = (desk.store, desk.store.personal)
        model.settings.cleanupEnabled = false
        let kedi = VocabularyTerm(text: "Kedi", source: .manual, fixCase: true)
        store.saveTerms([kedi])
        /// The sound decided for the name where the owner said "ready".
        func swapping(_ texts: [String]) {
            var left = texts[...]
            desk.controller.chain.steps[.hear] = { draft, _ in
                var draft = draft
                let text = left.popFirst() ?? ""
                draft.heard = text
                draft.swapped = text.replacingOccurrences(of: "ready", with: "Kedi")
                draft.swaps = [.init(heard: "ready", wanted: "Kedi")]
                return draft
            }
        }
        swapping(["we are ready to go", "is it ready"])
        for _ in 0..<2 {
            await desk.dictate()
            await desk.settle()
        }
        await DictationTests.wait { personal.uses[kedi.id]?.said == 2 }
        check("words are counted once they are delivered",
            personal.uses[kedi.id]?.said == 2 && personal.uses[kedi.id]?.swapped == 2 && desk.pasted.map(\.text) == ["we are Kedi to go", "is it Kedi"], "\(desk.pasted.map(\.text))")
        for item in store.items { desk.controller.saveEdit(item.id, text: item.deliveredText.replacingOccurrences(of: "Kedi", with: "ready")) }
        check("taken back twice, it is no longer listened for, and Sotto says so",
            personal.uses[kedi.id]?.stopped == true && personal.justStopped?.id == kedi.id
                && Listening.plan(terms: store.terms, uses: personal.uses, limit: 250).states[kedi.id] == .stopped
                && !Listening.heard(store, model.settings).contains { $0.id == kedi.id }, "\(personal.uses[kedi.id]?.undone ?? 0)")
        personal.startAgain(kedi.id)
        check("until the owner wants it again", Listening.heard(store, model.settings).contains { $0.id == kedi.id }, "")
        personal.flush()
        personal.reload()
        check("the counts outlast a restart", personal.uses[kedi.id]?.said == 2, "")
        // A history from before the counting.
        _ = try? store.db.exec("DELETE FROM personal")
        personal.reload()
        await personal.seedUses()
        check("what was said before counts too", personal.needsSeed == false && personal.uses[kedi.id] == nil && !store.items.isEmpty, "")
        store.update(store.items[0].id) { $0.cleanText = "Kedi again" }
        _ = try? store.db.exec("DELETE FROM personal")
        personal.reload()
        await personal.seedUses()
        check("a word said in the past is counted at the first start", personal.uses[kedi.id]?.said == 1, "\(personal.uses[kedi.id]?.said ?? 0)")

        await quietly(model, desk, check)
    }

    private static func quietly(_ model: AppModel, _ desk: DictationTests.Desk, _ check: SafetyTests.Check) async {
        let (store, settings, personal) = (desk.store, model.settings, desk.store.personal)
        let folder = Paths.root.appendingPathComponent("other-apps", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let places = QuietLearner.Places(wispr: folder.appendingPathComponent("flow.sqlite"), prompts: folder.appendingPathComponent("history.jsonl"))
        func prompt(_ text: String, _ session: String) -> String { #"{"display":"\#(text)","sessionId":"\#(session)"}"# + "\n" }
        do {
            let db = try SQLiteDB(path: places.wispr.path)
            try db.exec("CREATE TABLE History (id TEXT PRIMARY KEY, formattedText TEXT, asrText TEXT);")
            try db.exec("CREATE TABLE Dictionary (phrase TEXT, replacement TEXT, isDeleted INTEGER, isSnippet INTEGER);")
            for index in 0..<4 { try db.run("INSERT INTO History VALUES (?,?,?)", [.text("a\(index)"), .text("Ask about the Quillon timer today."), .null]) }
            try db.run("INSERT INTO Dictionary VALUES (?,?,0,1)", [.text("my work address"), .text("Harbor Lane 4\nPier 2")])
            try db.run("INSERT INTO Dictionary VALUES (?,?,1,1)", [.text("gone"), .text("gone")])
            db.close()
            try (prompt("ask the Tresorit team", "s1") + prompt("Tresorit is down", "s2")).write(to: places.prompts, atomically: true, encoding: .utf8)
        } catch { return check("made-up data of other apps", false, error.localizedDescription) }
        let bytes = { [places.wispr, places.prompts].map { try? Data(contentsOf: $0) } }
        let untouched = bytes()

        func said(_ text: String, times: Int, daysAgo: Double = 0.1) {
            for index in 0..<times {
                let id = "said-\(UUID().uuidString)"
                _ = try? store.beginRecording(id: id, targetApp: "Mail", audioFile: "none")
                store.update(id) {
                    $0.rawText = text
                    $0.status = .done
                    $0.createdAt = Date().addingTimeInterval(-daysAgo * 86_400 + Double(index))
                }
            }
        }
        said("the Zadarma account is ready", times: 4)
        let learner = QuietLearner(store: store, settings: settings, project: ProjectContext(settings: settings, personal: personal)) { false }
        settings[.learnsFromOthers] = .undecided
        await learner.run(places: places)
        func words() -> [String] { personal.proposals.filter { $0.kind == .word }.map(\.text).sorted() }
        check("whoever learned from other apps before has agreed", {
            var known = VocabularyTerm(text: "Grafana", source: .wisprFlow)
            known.enabled = false
            store.saveTerms([known])
            let agreed = settings.learnsFromOthers(store)
            settings[.learnsFromOthers] = .no
            let refused = settings.learnsFromOthers(store)
            settings[.learnsFromOthers] = .undecided
            store.deleteTerms([known.id])
            return agreed && !refused && !settings.learnsFromOthers(store)
        }(), "")
        check("other apps are not read before the owner agreed", words() == ["Zadarma"] && personal.learner.wisprUntil == nil, "\(words())")
        check("a proposal says where it comes from", personal.proposals.first?.from == "Said 4 times in Sotto", personal.proposals.first?.from ?? "none")
        check("nothing is added without a yes", !store.terms.contains { $0.key == "zadarma" }, "")

        settings[.learnsFromOthers] = .yes
        await learner.run(places: places)
        check("then their new words are found", words() == ["Quillon", "Zadarma"], "\(words())")
        check("and nothing in them changes or is copied", bytes() == untouched && (try? FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()) == ["flow.sqlite", "history.jsonl"], "")
        let after = (personal.learner.wisprUntil, personal.learner.claudeUntil, personal.learner.words["quillon"]?.inWispr)
        await learner.run(places: places)
        check("the next time only what is new is read", after.0 == 4 && personal.learner.words["quillon"]?.inWispr == 4 && personal.learner.claudeUntil == after.1, "\(after)")
        if let handle = try? FileHandle(forWritingTo: places.prompts) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data((prompt("Tresorit again", "s3") + #"{"display":"half a li"#).utf8))
            try? handle.close()
        }
        await learner.run(places: places)
        check("a line that is still being written waits", personal.learner.words["tresorit"]?.inPrompts == 3 && (personal.learner.claudeUntil ?? 0) > (after.1 ?? 0), "\(personal.learner.words["tresorit"]?.inPrompts ?? 0)")

        if let one = personal.proposals.first(where: { $0.text == "Quillon" }) { personal.decline(one) }
        if let one = personal.proposals.first(where: { $0.text == "Zadarma" }) { personal.accept(one) }
        said("Quillon and Zadarma", times: 5, daysAgo: 0.01)
        await learner.run(places: places)
        check("never means never, and yes adds the word",
            !words().contains("Quillon") && store.terms.contains { $0.text == "Zadarma" && $0.source == .sotto } && !words().contains("Zadarma"), "\(words())")
        personal.reload()
        check("both outlast a restart", personal.declined.contains("word:quillon"), "")

        await finder(desk, check)

        // Fading.
        var memory = LearnerMemory()
        memory.words["zadarma"] = .init(spoken: 8, at: Date().addingTimeInterval(-60 * 86_400), inSotto: 8, spellings: ["Zadarma": 8])
        await QuietLearner.add(VocabularyMiner.Corpus(), to: &memory, now: Date())
        check("old words fade", abs((memory.words["zadarma"]?.spoken ?? 0) - 2) < 0.1, "\(memory.words["zadarma"]?.spoken ?? 0)")

        // Added by itself, and taken out again.
        personal.addQuietly(Proposal(kind: .word, text: "Pumpernel", from: "Said 3 times in Sotto"))
        let added = store.terms.contains { $0.text == "Pumpernel" }
        if let one = personal.proposals.first(where: { $0.addedID != nil }) { personal.decline(one) }
        personal.addQuietly(Proposal(kind: .word, text: "Pumpernel", from: "Said 4 times in Sotto"))
        check("a word added by itself says so and goes for good", added && !store.terms.contains { $0.text == "Pumpernel" }, "")

        let text = "Please move the seed trays to the north side of the greenhouse before the frost comes back tonight"
        said(text, times: 2)
        said(text + ", thanks", times: 1)
        await learner.run(places: places)
        check("a text dictated three times is offered as a snippet", personal.proposals.contains { $0.kind == .snippet && $0.from.contains("3 times") }, "")

        let memoryNow = LearnerMemory(lastRun: Date().addingTimeInterval(-3_600))
        check("it runs once a day, idle, on power and with nothing going on",
            QuietLearner.isDue(LearnerMemory(), now: Date(), idle: 400, onPower: true, isBusy: false)
                && !QuietLearner.isDue(memoryNow, now: Date(), idle: 400, onPower: true, isBusy: false)
                && !QuietLearner.isDue(LearnerMemory(), now: Date(), idle: 20, onPower: true, isBusy: false)
                && !QuietLearner.isDue(LearnerMemory(), now: Date(), idle: 400, onPower: false, isBusy: false)
                && !QuietLearner.isDue(LearnerMemory(), now: Date(), idle: 400, onPower: true, isBusy: true), "")
        check("Wispr Flow's snippets can be read", VocabularyMiner.wisprSnippets(places.wispr).map { $0.phrase + "=" + $0.text } == ["my work address=Harbor Lane 4\nPier 2"], "")
    }

    /// The daily finder: what was answered takes no place, and a new name is no mistake for one that looks like it.
    private static func finder(_ desk: DictationTests.Desk, _ check: SafetyTests.Check) async {
        let (store, personal) = (desk.store, desk.store.personal)
        let now = Date()
        func memory(_ words: [(String, Int)]) -> LearnerMemory {
            var memory = LearnerMemory()
            for (word, times) in words { memory.words[word.lowercased()] = .init(spoken: Double(times), at: now, inSotto: times, spellings: [word: times * 10]) }
            return memory
        }
        func found(_ words: [(String, Int)], heard: [String] = [], _ terms: [VocabularyTerm]) async -> [Proposal] {
            await QuietLearner.proposals(memory(words), corpus: .init(heard: heard), existing: terms, now: now, personal: personal)
        }
        let refused = ["Brindlow", "Corvanta", "Dremmel", "Fennwick", "Gorvane", "Hallstrom", "Jorvell", "Krestin", "Lombrey", "Mervanti", "Norvick", "Ostrava", "Pelloric"]
        personal.propose(refused.map { Proposal(kind: .word, text: $0, from: "x") })
        for one in personal.proposals where refused.contains(one.text) { personal.decline(one) }
        let waiting = ["Quistel", "Rovanda", "Skelmor"]
        personal.propose(waiting.map { Proposal(kind: .word, text: $0, from: "x") })
        let first = await found(refused.map { ($0, 40) } + waiting.map { ($0, 30) } + [("Tavrick", 4)], store.terms)
        check("a new name is found behind a dozen refused and waiting ones", first.contains { $0.text == "Tavrick" } && !first.contains { refused.contains($0.text) }, "\(first.map(\.text))")
        for one in personal.proposals where waiting.contains(one.text) { personal.decline(one) }

        let line = [VocabularyTerm(text: "Harborline", source: .manual)]
        let view = await found([("Harborview", 4)], heard: ["ask Harborview", "call Harborview"], line)
        check("a name that only resembles an entry is a new word, not a mistake", view.map(\.kind) == [.word] && view.first?.text == "Harborview", "\(view.map { ($0.kind, $0.text) })")
        let once = await found([], heard: ["ask Harberline"], line), twice = await found([], heard: ["ask Harberline", "call Harberline"], line)
        check("a mistake needs two hearings", once.isEmpty && twice.first?.kind == .spelling && twice.first?.aliases == ["Harberline"], "\(once.map(\.text)) \(twice.map(\.aliases))")
        let days = await found([("Harberline", 2)], heard: ["ask Harberline"], line)
        check("which may be on two days", days.first?.kind == .spelling, "\(days.map(\.text))")

        store.saveTerms(line)
        if let one = twice.first {
            personal.propose([one])
            if let row = personal.proposals.first(where: { $0.kind == .spelling }) { personal.acceptAsWord("Harberline", of: row) }
        }
        check("the other answer keeps it as a word of its own, for good",
            store.terms.contains { $0.text == "Harberline" } && store.terms.first { $0.text == "Harborline" }?.aliases.isEmpty == true
                && !personal.proposals.contains { $0.kind == .spelling } && VocabularyText.apply(store.terms, to: "ask Harberline") == "ask Harberline", "")
        let refusedForm = await found([("Harberline", 4)], heard: ["ask Harberline", "call Harberline"], line)
        check("and it is never called a mistake again", !refusedForm.contains { $0.kind == .spelling }, "\(refusedForm.map { ($0.kind, $0.text) })")
        func clear(_ kind: Proposal.Kind, _ text: String, _ aliases: [String] = []) -> Bool { PersonalStore.isClear(Proposal(kind: kind, text: text, aliases: aliases, from: "x"), terms: line) }
        check("Add All leaves out what looks like an entry", clear(.word, "Tavrick") && !clear(.word, "Harborview") && !clear(.spelling, "Harborline", ["Harborlin"]) && !clear(.word, "Zadarmo", ["Zadermo"]), "")
        store.deleteTerms(Set(store.terms.filter { $0.key.hasPrefix("harb") }.map(\.id)))
    }

    /// A meeting listens for its own names.
    private static func meetingNames(_ check: SafetyTests.Check) {
        let names = MeetingController.namesToHear(people: ["Ilse Vandenberg", "bram@example.com", "Bo"], usual: ["Joaquin Pereda", "Ilse Vandenberg"], title: "Quillon kickoff on Tuesday")
        check("a meeting listens for attendees, its title and who usually comes",
            names == ["Ilse Vandenberg", "Ilse", "Vandenberg", "Quillon", "Joaquin Pereda", "Joaquin", "Pereda"], "\(names)")
        let now = Date()
        func meeting(_ id: String, _ people: [String], hoursAgo: Double, minutes: Double = 30, _ status: Meeting.Status = .done, named: [String: String] = [:], forgotten: [String]? = nil) -> Meeting {
            var meeting = Meeting(id: id, createdAt: now.addingTimeInterval(-hoursAgo * 3_600))
            (meeting.duration, meeting.status) = (minutes * 60, status)
            (meeting.details.people, meeting.details.speakerNames, meeting.details.forgottenNames) = (people, named, forgotten)
            meeting.details.suggestions = ["s9": NameSuggestion(name: "Guessed Person", reason: .brief)]
            return meeting
        }
        let running = meeting("a", ["Ilse Vandenberg"], hoursAgo: 0.2, minutes: 0, .recording)
        let last = meeting("b", ["Joaquin Pereda"], hoursAgo: 2, named: ["s1": "Saoirse", "s2": "Xiomara"], forgotten: ["xiomara"])
        let before = meeting("c", ["Katarzyna"], hoursAgo: 3.5), old = meeting("d", ["Ruaridh"], hoursAgo: 6)
        func nearby(_ meetings: [Meeting]) -> [String] { MeetingController.peopleNearby(meetings, now: now) }
        check("a dictation listens for the people of the running meeting and of the last one, not for guesses or forgotten names",
            nearby([old, before, last, running]) == ["Ilse Vandenberg", "Ilse", "Vandenberg", "Joaquin Pereda", "Joaquin", "Pereda", "Saoirse"], "\(nearby([old, before, last, running]))")
        check("some hours after a meeting its names are gone", nearby([old]).isEmpty, "\(nearby([old]))")
        check("never for more than there is room", MeetingController.namesToHear(people: (0..<200).map { "Person\($0)" }, usual: [], title: "").count == NameFinder.mostExtra, "")
    }

    // MARK: Apps

    private static func profiles(_ check: SafetyTests.Check) {
        let chat = AppGroup.chat.start
        for (text, wanted) in [
            ("On my way.", "On my way"), ("On my way. See you at five.", "On my way. See you at five"), ("Really?", "Really?"), ("Wait...", "Wait..."),
            ("See you at 5 p.m.", "See you at 5 p.m."), ("Bring tape, screws, etc.", "Bring tape, screws, etc."), ("One. Two. Three. Four.", "One. Two. Three. Four."),
            ("Two things.\nThe second.", "Two things.\nThe second."), (".", ""),
        ] where text != "." {
            check("chat, \(text.debugDescription)", chat.finish(text, said: text) == wanted, chat.finish(text, said: text))
        }
        let flat = AppProfile(lists: false)
        check("a list becomes a sentence", flat.finish("Bring:\n- tape\n- screws\n- a saw", said: "bring tape screws and a saw") == "Bring: tape, screws, and a saw.", flat.finish("Bring:\n- tape\n- screws\n- a saw", said: ""))
        check("text without a list stays", flat.finish("First line.\n\nSecond line.", said: "") == "First line.\n\nSecond line.", "")

        func place(_ title: String?, _ address: String? = nil) -> String? {
            AppPlace(DictationContext(appName: "Chrome", bundleID: "com.google.Chrome", windowTitle: title, appKind: .browser, document: address))?.name
        }
        check("a browser is what it shows",
            place("Inbox (3) - robin@example.com - Gmail") == "Gmail" && place("general | Greenhouse - Slack - Google Chrome") == "Slack"
                && place("How to leave Slack for good") == "Chrome" && place("Anything", "https://app.slack.com/client/T1") == "Slack"
                && place("Slack", "https://example.com/slack") == "Chrome" && place(nil) == "Chrome", "\(place("general | Greenhouse - Slack - Google Chrome") ?? "")")

        var choices = AppChoices()
        let slack = AppPlace(id: "com.tinyspeck.slackmacgap", name: "Slack", kind: .chat)
        check("apps start with the choices of their kind", choices.profile(slack) == AppGroup.chat.start && choices.profile(.other) == AppProfile(), "")
        choices.set(AppProfile(cleanup: .rewrite), for: slack)
        choices.set(AppProfile(cleanup: .off), for: .chat)
        let again = (try? JSONEncoder().encode(choices)).flatMap { try? JSONDecoder().decode(AppChoices.self, from: $0) }
        check("one app can be different", again?.profile(slack).cleanup == .rewrite && again?.profile(.chat).cleanup == .off && again?.places[slack.id]?.name == "Slack", "")
        choices.set(nil, for: slack)
        check("and go back", choices.profile(slack).cleanup == .off && choices.places.isEmpty, "")
        check("the choices read as a sentence", AppProfile(finalPeriod: false).summary(usual: "Tidy") == "Tidy, no final period", "")

        var habits = AppHabits()
        let three = [habits.chose(.rewrite, in: "a"), habits.chose(.rewrite, in: "b"), habits.chose(.rewrite, in: "a"), habits.chose(.rewrite, in: "a"), habits.chose(.rewrite, in: "a")]
        check("the third time in the same app it is offered, once", three == [false, false, false, true, false], "\(three)")
        var mixed = AppHabits()
        check("not when the choices differ", ![.off, .tidy, .off, .tidy].map { mixed.chose($0, in: "a") }.contains(true), "")
    }

    private static func perApp(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        model.settings.cleanupEnabled = true
        desk.models.polish = .notDownloaded
        let places = AppPlaces(store: desk.store, settings: model.settings)
        let slack = DictationContext(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap", appKind: .chat)
        desk.controller.completeContext = { _ in
            var context = slack
            context.profile = places.profile(for: slack)
            return context
        }
        desk.hears(["On my way.", "On my way."])
        await desk.dictate()
        await desk.settle()
        check("a chat message loses its last period, the original keeps it", desk.pasted.map(\.text) == ["On my way"] && desk.store.items.first?.rawText == "On my way.", "\(desk.pasted.map(\.text))")
        model.settings.setOn(.appProfiles, false)
        await desk.dictate()
        await desk.settle()
        check("with the switch off it stays", desk.pasted.last?.text == "On my way.", "")
        model.settings.setOn(.appProfiles, true)

        guard let place = AppPlace(slack) else { return }
        places.see(place)
        var offered: AppProfile.Cleanup?
        places.onOffer = { offered = $1 }
        for _ in 0..<3 { places.changedCleanup(to: .rewrite) }
        check("three changes by hand and Sotto offers to keep it", offered == .rewrite && places.offer?.place == place, "")
        places.acceptOffer()
        check("a yes keeps it for this app", model.settings[.appChoices].profile(place) == AppProfile(cleanup: .rewrite, finalPeriod: false) && places.offer == nil, "")
        var asked: (style: AppSettings.CleanupStyle?, off: Bool) = (nil, false)
        asked.style = places.profile(for: slack)?.style
        places.set(AppProfile(cleanup: .off), for: place)
        asked.off = places.profile(for: slack)?.cleanup == .off
        check("cleanup follows the app", asked.style == .rewrite && asked.off, "")
        var draft = Draft(id: "x")
        draft.heard = "um on my way now"
        draft.context.profile = places.profile(for: slack)
        desk.models.polish = .ready
        let tools = DictationTools(store: desk.store, settings: model.settings, models: desk.models, transcriber: model.transcriber, cleaner: model.cleaner)
        draft = await PersonalStep.cleanup(draft, tools)
        check("no cleanup in this app means none", draft.cleaned == nil && draft.run.cleanup == "off", draft.run.cleanup ?? "none")
        model.settings.reset(.appChoices)
    }

    // MARK: Snippets

    private static let stored = [
        Snippet(phrase: "my work address", text: "Harbor Lane 4\nPier 2\n1000 Port"), Snippet(phrase: "standup template", text: "Yesterday:\nToday:\nBlocked:"),
        Snippet(phrase: "standup template long", text: "LONG"), Snippet(phrase: "today's line", text: "{date}: "), Snippet(phrase: "review this", text: "Review:\n{clipboard}"),
    ]

    private static func snippets(_ check: SafetyTests.Check) {
        func whole(_ text: String) -> String? { Snippets.whole(text, stored)?.phrase }
        check("the whole dictation can be the phrase",
            whole("My work address.") == "my work address" && whole("my work-address") == "my work address" && whole("Todays line") == "today's line"
                && whole("insert standup template") == "standup template", "")
        // The words in passing: none of these may become a snippet.
        let passing = [
            "my work address changed", "what is my work address", "I sent my work address to Bram", "the standup template is old", "can you review this", "review this please",
            "insert the standup template", "insert a coin", "work address", "my address", "he inserted my work address", "reinsert my work address", "standup", "insert",
        ]
        let wrong = passing.filter { whole($0) != nil || Snippets.expand($0, stored) != $0 }
        check("\(passing.count) sentences that only mention a phrase stay", wrong.isEmpty, "\(wrong)")
        check("inside a sentence it needs insert",
            Snippets.expand("Send it to insert my work address, please", stored) == "Send it to Harbor Lane 4\nPier 2\n1000 Port, please"
                && Snippets.expand("Insert \u{201C}standup template\u{201D}.", stored) == "Yesterday:\nToday:\nBlocked:.", Snippets.expand("Insert \u{201C}standup template\u{201D}.", stored))
        check("the longest phrase wins", Snippets.expand("insert standup template long", stored) == "LONG", "")
        check("two in one sentence", Snippets.expand("insert standup template and insert my work address", stored) == "Yesterday:\nToday:\nBlocked: and Harbor Lane 4\nPier 2\n1000 Port", "")
        let day = Date(timeIntervalSince1970: 1_798_000_000)
        check("today's date is filled in", Snippets.dated("On {date}", now: day) == "On " + day.formatted(date: .long, time: .omitted), "")
        check("an everyday phrase gets a warning",
            Snippets.problem(with: "thank you", others: [], isEveryday: English.isEveryday) != nil && Snippets.problem(with: "my work address", others: [], isEveryday: English.isEveryday) == nil
                && Snippets.problem(with: "My work address", others: stored, isEveryday: English.isEveryday) != nil, "")
        let base = "please move the seed trays to the north side of the greenhouse before the frost comes back"
        check("texts said nearly the same way are found, others are not",
            Snippets.isNearlySame(base, base + " tonight") && !Snippets.isNearlySame(base, "please move the tables to the south side of the hall before the guests come in on Friday")
                && !Snippets.isNearlySame("yes do that", "yes do that"), "")
    }

    private static func snippetsInUse(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        desk.store.personal.save(stored)
        model.settings.cleanupEnabled = true
        desk.models.polish = .ready
        PersonalStep.clipboard = { "a secret from the clipboard" }
        defer { PersonalStep.clipboard = PersonalStep.system }
        desk.hears(["My work address.", "Review this.", "my work address"])
        await desk.dictate()
        await desk.settle()
        check("a snippet is pasted exactly, without the model", desk.pasted.map(\.text) == [stored[0].text] && desk.store.runs[desk.store.items[0].id]?.cleanup == "snippet", "\(desk.pasted.map(\.text))")
        await DictationTests.wait { desk.store.personal.snippets.first?.used == 1 }
        check("the original says what was said", desk.store.items.first?.rawText == "My work address." && desk.store.personal.snippets.first?.used == 1, "")
        await desk.dictate()
        await desk.settle()
        check("the clipboard is pasted but not kept", desk.pasted.last?.text == "Review:\na secret from the clipboard" && desk.store.items.first?.deliveredText == "Review:\n{clipboard}", desk.store.items.first?.deliveredText ?? "")
        model.settings.setOn(.snippets, false)
        desk.models.polish = .notDownloaded
        await desk.dictate()
        await desk.settle()
        check("with the switch off a phrase is only words", desk.pasted.last?.text == "my work address", "")
        model.settings.setOn(.snippets, true)
        // Inside a sentence, cleanup sees the phrase and must leave it.
        var draft = Draft(id: "y")
        draft.heard = "send it to insert my work address"
        let tools = DictationTools(store: desk.store, settings: model.settings, models: desk.models, transcriber: model.transcriber, cleaner: model.cleaner)
        draft = await PersonalStep.cleanup(draft, tools)
        check("inside a sentence it is filled in after cleanup", draft.text == "send it to " + stored[0].text && draft.snippets.count == 1, draft.text)
    }

    // MARK: About me and teaching

    private static func about(_ check: SafetyTests.Check) {
        var about = AboutMe()
        about.set(.writing, "- No exclamation marks.\n\n* Short sentences.\n")
        check("one line is one wish", about.lines(.writing) == ["No exclamation marks.", "Short sentences."] && about.unused(.writing) == 0, "")
        about.set(.writing, (0..<9).map { "Wish number \($0) that is a little longer." }.joined(separator: "\n"))
        check("a text that is too long says how much is not used", about.used(.writing).count == 6 && about.unused(.writing) == 3, "\(about.unused(.writing))")
        about.set(.working, "Harborline is the client with the crane.\nThe Quillon timer is late.\nLunch is at noon.")
        let lines = about.relevant(to: "tell harborline we are late", isEveryday: English.isEveryday)
        check("only a line about something that was mentioned is used", lines == ["Harborline is the client with the crane."], "\(lines)")
        check("none when nothing is", about.relevant(to: "the crane is late for lunch", isEveryday: English.isEveryday).isEmpty, "")
        check("what the model was only told may not be written",
            AboutMe.leaks("Dana, my sister, comes at noon.", said: "dana comes at noon", told: ["my sister"])
                && !AboutMe.leaks("My sister Dana comes at noon.", said: "my sister dana comes at noon", told: ["my sister"]) && !AboutMe.leaks("Dana comes.", said: "dana comes", told: []), "")
        let note = VocabularyTerm(text: "Dana", kind: .person, note: "my sister")
        check("a misheard name may be put right", !AboutMe.leaks("Tell Harborline.", said: "tell harbor line", told: ["Harborline is the client"]), "")
        check("a line is found for a misheard name", about.relevant(to: "tell harbor line we are late", isEveryday: English.isEveryday).count == 1, "")
        check("a note on a person reaches cleanup only with its switch",
            VocabularyText.glossary(for: "ask dana", terms: [note], describe: true, notes: true) == ["Dana (a person's name, my sister)"]
                && VocabularyText.glossary(for: "ask dana", terms: [note], describe: true) == ["Dana (a person's name)"], "")
        check("corrections show how the owner writes",
            WritingHabit.seen(from: "Great, see you there!", to: "Great, see you there.") == [.noExclamation]
                && WritingHabit.seen(from: "Hi Bram, the crane is late.", to: "The crane is late.") == [.noGreeting]
                && WritingHabit.seen(from: "It is late, do not wait.", to: "It's late, don't wait.") == [.shortForms]
                && WritingHabit.seen(from: "It is late!", to: "We will meet tomorrow at the harbor instead").isEmpty, "\(WritingHabit.seen(from: "It is late, do not wait.", to: "It's late, don't wait."))")
        let texts = ["The Quillon timer is late again", "ask Bram about the Quillon timer", "lunch at noon"]
        check("a drafted line needs a name from two texts and no other words",
            AboutWriter.workLines("- Quillon is the timer that is late.\nQuillon is a German startup.\nLunch is at noon.\nNONE", texts: texts, isEveryday: English.isEveryday) == ["Quillon is the timer that is late."],
            "\(AboutWriter.workLines("- Quillon is the timer that is late.\nQuillon is a German startup.\nLunch is at noon.\nNONE", texts: texts, isEveryday: English.isEveryday))")
    }

    private static func teaching(_ model: AppModel, _ check: SafetyTests.Check) {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        let store = desk.store
        func said(_ text: String) -> String {
            let id = UUID().uuidString
            _ = try? store.beginRecording(id: id, targetApp: nil, audioFile: "none")
            store.update(id) {
                $0.rawText = text
                $0.status = .done
            }
            return id
        }
        let id = said("Ask zadarmer about the phone, zadarmer knows.")
        let teaching = Teaching(store: store, controller: desk.controller)
        teaching.begin(selected: nil)
        check("the word that looks wrong is filled in", teaching.wrong == "zadarmer" && !teaching.canSave, teaching.wrong)
        teaching.right = "Zadarma"
        teaching.save()
        let term = store.terms.first
        check("teaching saves the word, its misheard form and puts the last text right",
            term?.text == "Zadarma" && term?.aliases == ["zadarmer"] && store.item(id)?.deliveredText == "Ask Zadarma about the phone, Zadarma knows." && store.item(id)?.rawText == "Ask zadarmer about the phone, zadarmer knows.",
            store.item(id)?.deliveredText ?? "")
        let other = said("The quill on the desk is late.")
        teaching.begin(selected: "quill on")
        teaching.right = "Quillon"
        check("an everyday word is said to be one", teaching.isOrdinary, "")
        teaching.save()
        check("it is learned without replacing the everyday words", store.terms.last?.text == "Quillon" && store.terms.last?.aliases.isEmpty == true && store.item(other)?.deliveredText == "The Quillon the desk is late.", store.item(other)?.deliveredText ?? "")
        teaching.begin(selected: String(repeating: "a whole paragraph ", count: 20))
        check("a selected paragraph is not a word", teaching.wrong.isEmpty, teaching.wrong)
        var person = VocabularyTerm(text: "Ilse", kind: .person, note: "sister")
        person.updateVoice { $0.add([VoiceSample(print: VoiceTests.voice(1), seconds: 30, source: .call)]) }
        store.saveTerms([person])
        teaching.begin(selected: "Ilsa")
        teaching.right = "Ilse"
        teaching.save()
        let now = store.terms.first { $0.id == person.id }
        check("a person stays a person", now?.kind == .person && now?.note == "sister" && now?.knowsVoice == true && now?.aliases == ["Ilsa"], "")
    }

    // MARK: The Directory

    private static func undo(_ model: AppModel, _ check: SafetyTests.Check) {
        let url = Paths.root.appendingPathComponent("undo.sqlite")
        guard let store = try? Store(vault: model.vault, url: url) else { return check("a store", false, "") }
        func person(_ name: String, _ voice: Int) -> VocabularyTerm {
            var person = VocabularyTerm(text: name, aliases: [name + "e"], kind: .person, note: "note \(voice)")
            person.updateVoice { $0.add([VoiceSample(print: VoiceTests.voice(voice), seconds: 30, source: .call, meetingID: "m\(voice)", speaker: "s1")]) }
            return person
        }
        let (dana, dana2, bram) = (person("Dana Lopez", 1), person("Dana", 2), person("Bram", 3))
        store.saveTerms([dana, dana2, bram])
        store.personal.setUse(WordUse(said: 4), of: dana.id)
        // A voice in a past meeting that carries the name.
        _ = try? store.beginMeeting(id: "m1", micFile: "none", systemFile: "none")
        store.updateMeeting("m1") {
            $0.status = .done
            $0.details.speakerNames = ["s1": "Dana Lopez"]
            $0.details.heard = ["s1": HeardVoice(samples: [VoiceSample(print: VoiceTests.voice(1), seconds: 30, source: .call)])]
        }
        let all = store.terms
        store.removeTerms([dana.id, bram.id])
        let other = try? Store(vault: model.vault, url: url)
        check("a deleted entry is gone from sight, and still on disk until the undo time is over",
            store.terms.map(\.text) == ["Dana"] && other?.terms.count == 3 && store.meeting("m1")?.details.heard?["s1"] != nil && store.removed.message.contains("2 entries"), store.removed.message)
        store.undoRemoving()
        check("undo brings back everything, voices included", store.terms == all && store.removed.isEmpty && store.personal.uses[dana.id]?.said == 4, "")
        store.removeTerms([dana.id])
        store.finishRemoving()
        check("when the time is over the voice goes too",
            store.terms.count == 2 && store.meeting("m1")?.details.heard?["s1"] == nil && store.personal.uses[dana.id] == nil
                && (try? Store(vault: model.vault, url: url))?.terms.count == 2, "")
        store.removeTerms([bram.id])
        store.saveTerms([VocabularyTerm(text: "Bram", kind: .person)])
        check("the same name typed again is a new entry", store.removed.isEmpty && store.terms.filter { $0.text == "Bram" }.count == 1 && store.terms.last?.knowsVoice == false, "")

        // Two entries for one person.
        store.deleteTerms(Set(store.terms.map(\.id)))
        store.saveTerms([dana, dana2])
        store.joinTerms([dana.id, dana2.id], into: dana.id)
        let joined = store.terms.first
        check("two entries become one person with both voices",
            store.terms.count == 1 && joined?.formerNames == ["Dana"] && joined?.voiceProfile.samples.count == 2 && joined?.note == "note 1, note 2", "\(joined?.note ?? "")")
        check("earlier meetings of either are theirs", PeopleBook(terms: store.terms, ownName: "Robin").person(named: "Dana")?.id == "term:" + dana.id, "")
        store.undoRemoving()
        check("and can be two again", Set(store.terms) == Set([dana, dana2]), "")
        store.joinTerms([dana.id, dana2.id], into: dana.id)
        store.forgetVoices(of: [dana.id])
        store.undoRemoving()
        check("a voice forgotten in between stays forgotten", store.terms.count == 2 && !store.terms.contains(where: \.knowsVoice), "")

        let again = WordsPage.adding("dana lopez", aliases: "Dayna", kind: .term, to: [dana])
        check("a known word typed again keeps its kind, note and voice",
            again?.id == dana.id && again?.kind == .person && again?.note == dana.note && again?.knowsVoice == true && again?.aliases.contains("Dayna") == true, "")
        check("a new word gets the kind that was chosen", WordsPage.adding("Harborline", aliases: "", kind: .company, to: [dana])?.kind == .company, "")
        let old = Data(#"{"id":"a","text":"Kedi","aliases":[],"source":"manual","enabled":true,"createdAt":0,"fixCase":true}"#.utf8)
        check("entries from before still load", (try? JSONDecoder().decode(VocabularyTerm.self, from: old))?.isPinned == false, "")
    }

    private static func storage(_ model: AppModel, _ check: SafetyTests.Check) {
        let url = Paths.root.appendingPathComponent("personal.sqlite")
        guard let store = try? Store(vault: model.vault, url: url) else { return check("a store", false, "") }
        let personal = store.personal
        personal.save(Snippet(phrase: "quokka phrase", text: "quokka text"))
        personal.setAbout(.working, "quokka project")
        personal.propose([Proposal(kind: .word, text: "Quokka", from: "said")])
        personal.setUse(WordUse(said: 3), of: "x")
        let again = try? Store(vault: model.vault, url: url)
        check("what Sotto knows of the owner outlasts a restart",
            again?.personal.snippets.count == 1 && again?.personal.about.working == "quokka project" && again?.personal.proposals.count == 1 && again?.personal.uses["x"]?.said == 3, "")
        let bytes = ["", "-wal"].compactMap { try? Data(contentsOf: URL(fileURLWithPath: url.path + $0)) }
        check("and is sealed", !bytes.contains { $0.range(of: Data("quokka".utf8)) != nil || $0.range(of: Data("Quokka".utf8)) != nil }, "")
        // Something that cannot be read is left alone.
        _ = try? again?.db.run("UPDATE personal SET data_enc = ? WHERE id = 'snippets'", [.blob(Data([1, 2, 3]))])
        again?.personal.reload()
        again?.personal.save(Snippet(phrase: "new", text: "new"))
        let blob = try? again?.db.query("SELECT data_enc FROM personal WHERE id = 'snippets'") { $0.blob(0) }
        check("what cannot be read is not overwritten", blob?.first == Data([1, 2, 3]), "")
        store.deleteAll()
        check("Delete Everything takes it too", (try? store.db.scalarInt("SELECT COUNT(*) FROM personal")) == 0 && personal.snippets.isEmpty && personal.uses.isEmpty && personal.proposals.isEmpty, "")
    }

    /// Off has to be 3.0.
    private static func allOff(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        model.settings.cleanupEnabled = false
        let store = desk.store
        store.saveTerms([VocabularyTerm(text: "Kedi", aliases: ["keti"], source: .manual, fixCase: true)])
        store.personal.save(stored)
        desk.controller.completeContext = { _ in DictationContext(bundleID: "com.apple.Terminal", appKind: .terminal, projectWords: greenhouse) }
        let others = Feature.all.filter(model.settings.isOn)
        for feature in Feature.all { model.settings.setOn(feature, false) }
        defer { others.forEach { model.settings.setOn($0, true) } }
        let said = ["my work address", "open index dot ts in the dictation controller, keti.", "Insert standup template."]
        desk.hears(said)
        for _ in said {
            await desk.dictate()
            await desk.settle()
        }
        check("with all of it off a dictation comes out as in 3.0", desk.pasted.map(\.text) == said.map { VocabularyText.apply(store.terms, to: $0) }, "\(desk.pasted.map(\.text))")
        check("and nothing is counted", store.personal.uses.isEmpty, "")
        others.forEach { model.settings.setOn($0, true) }
        desk.hears(["open index dot ts in dictation controller, keti."])
        await desk.dictate()
        await desk.settle()
        check("with it on the project's names are written", desk.pasted.last?.text == "open index.ts in DictationController, Kedi.", desk.pasted.last?.text ?? "")
    }

    // MARK: Pictures

    static func snapshots(_ model: AppModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let small = NSSize(width: 780, height: 520), usual = NSSize(width: 940, height: 640), large = NSSize(width: 1_500, height: 950)
        func shot(_ name: String, _ size: NSSize, dark: Bool = false, _ view: some View) async {
            let look = AnyView(DashboardWindow.shared.environment(view).tint(Theme.accent).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light))
            let window = SelfTest.stage(look, size: size, dark: dark)
            try? await Task.sleep(nanoseconds: 700_000_000)
            SelfTest.capture(window, to: folder.appendingPathComponent("\(name)-\(Int(size.width))\(dark ? "-dark" : "").png"))
            window.orderOut(nil)
        }
        model.settings.setOn(.aboutMe, true)
        model.models.boost = .ready
        for page in DirectoryView.Page.allCases { await shot("empty-\(page.rawValue)", usual, DirectoryView(page: page)) }
        PracticeData.fill(model)
        for (size, dark) in [(small, false), (usual, false), (usual, true), (large, false)] {
            for page in DirectoryView.Page.allCases { await shot(page.rawValue, size, dark: dark, DirectoryView(page: page)) }
        }
        for dark in [false, true] {
            await shot("proposals", NSSize(width: 600, height: 480), dark: dark, ProposalsSheet())
            await shot("snippet-editor", NSSize(width: 520, height: 420), dark: dark, SnippetEditor(snippet: Snippet(phrase: "thank you", text: "Thank you, {date}\n{clipboard}")))
            let teaching = Teaching(store: model.store, controller: model.controller)
            teaching.begin(selected: "pergola")
            teaching.right = "Pergolazzi"
            await shot("teach", NSSize(width: 420, height: 300), dark: dark, TeachView(teaching: teaching))
            await shot("settings-apps", NSSize(width: 640, height: 760), dark: dark, Form { DirectorySection(); AppsSection() }.formStyle(.grouped))
        }
        await shot("adding", small, WordsPage(draft: "Marek"))
        if let term = model.store.terms.first(where: { $0.text == "Marek" }) { model.store.removeTerms([term.id]) }
        await shot("undo", small, WordsPage())
        model.store.finishRemoving()
        print("personal snapshots: \(folder.path)")
    }
}
