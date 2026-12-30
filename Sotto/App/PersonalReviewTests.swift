import Foundation

/// Mistakes two reviews found in the personal lane, by their number in the
/// review (L...). Part of `--only personal`. The sentences here are not the
/// reviewers' alone: each kind has more of its own.
@MainActor
enum PersonalReviewTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        phrases(check)
        await takenBack(model, check)
        await network(check)
        await learner(model, check)
        await forms(model, check)
        takeOut(model, check)
        teaching(model, check)
        names(check)
        await clipboard(model, check)
        await chat(model, check)
        places(model, check)
        changedBack(model, check)
        third(check)
    }

    // MARK: L13, L38: everyday words that are also a type

    /// Names as a project with a few hundred types has them.
    static let crowd = [
        "LastWord", "SendWords", "CatchUp", "TimedOut", "KeepTrying", "HomeView", "HeardWords", "OldVersion", "SearchResults", "HomePage", "SignUp",
        "HistoryView", "ModelStatus", "MainView", "SearchIndex", "DarkMode", "RealTime", "FullScreen", "PlainText", "EditMode", "NextStep", "FirstRun",
        "WorkAhead", "TakeBack", "LongText", "ShortForm", "OpenQuestion", "ActionItems", "MeetingNotes", "LiveNames", "PeopleBook", "WordCount",
        "SpeechModel", "SoundCheck", "QuietPlace", "NewLine", "DoubleTap", "BackUp", "SetUp", "LogIn", "FileName", "UserName", "TimeOut", "CheckIn",
        "APIKey", "JSONFile", "EmailAddress", "BlogPost", "VideoCall", "PhoneNumber", "ReleaseNotes", "TestRun", "BigPicture", "PointOfView",
        "GithubIssue", "DockerImage", "PythonScript", "SwiftPackage", "WebSite", "OnlineStatus", "PasswordReset", "ErrorMessage", "RedButton", "SafePlace",
        "DictationController", "PumpRelayDriver", "AudioRingBuffer", "ZadarmaClient", "HTTPServer", "AppModel", "CaseManager", "TextReader", "StepByStep",
        "ChangeOfMind", "RoundTrip", "ShelfLife", "RuleOfThumb", "FreshStart", "HardStop", "DeadLine", "FeedBack", "WorkFlow", "KeyWord", "ScreenShot",
    ]
    static let crowded = ProjectWords(
        project: "crowd", types: crowd, files: ["HomeView.swift", "last-word.py", "index.ts", "SearchIndex.swift", "README.md"], prose: "Read it first.",
        isEveryday: English.isEverydayWord)

    static let ordinary = [
        "She always wants the last word in every meeting.", "Please send words of thanks to the whole team.", "Let's catch up tomorrow.",
        "The request timed out twice.", "Keep trying until it works.", "What was the last word you heard?", "The home view is too crowded.",
        "It should send words one by one.", "I heard words that made no sense.", "In the old version it was better.", "Let me catch up first.",
        "The search results are wrong.", "Our homepage is slow.", "The signup is broken.", "Look at the history view.", "What did the model status say?",
        "The main view is empty.", "The search index is out of date.", "In dark mode it is hard to read.", "It happens in real time.",
        "In full screen the button is gone.", "Paste it in plain text.", "In edit mode nothing works.", "The next step is to call them.",
        "On the first run it asks for a name.", "We can work ahead on Friday.", "I take back what I said.", "That is an open question.",
        "Open questions go to the end.", "Send me the meeting notes.", "Open meeting notes from last week.", "Read the release notes before you update.",
        "In search results we show three lines.", "The word count is too high.", "Do a sound check before the talk.", "Start a new line here.",
        "A double tap opens it.", "Back up the folder first.", "Make a backup of the backup.", "Set up the table.", "The setup takes a minute.",
        "I cannot log in.", "The login page is down.", "The filename is too long.", "What is your username?", "There was a timeout after a minute.",
        "Check in with Bram.", "The API key is wrong.", "Rotate the api key today.", "Send me the json file.", "The email address bounced.",
        "Write a blog post about it.", "We have a video call at five.", "Type last word and press Return.", "What is the phone number?",
        "It was only a test run.", "Look at the big picture.", "From my point of view it is fine.", "Close the github issue.", "Pull the docker image.",
        "Run the python script again.", "Open the website.", "The error message is not clear.", "Press the red button.", "Put it in a safe place.",
        "In class we catch up on reading.", "Open last word of the file.", "Rename the last word in the title.", "Go step by step.",
        "It was a change of mind.", "The round trip takes an hour.", "As a rule of thumb, wait a day.", "We need a fresh start.", "Friday is a hard stop.",
        "The deadline is Monday.", "Thanks for the feedback.", "The workflow is slow.", "Send me a screenshot.", "Open case manager files for the client.",
        "My catch up class is on Monday.", "In home view of the street it looks small.", "He is in case manager training.",
    ]

    private static func phrases(_ check: SafetyTests.Check) {
        let wrong = ordinary.compactMap { text -> String? in
            let got = crowded.apply(to: text).text
            return got == text ? nil : got
        }
        check("L13, L38: \(ordinary.count) everyday sentences stay as they were said", wrong.isEmpty, "\(wrong.count) changed: \(wrong.prefix(6))")
        let pointed: [(String, String)] = [
            ("The last word class is too long.", "The LastWord class is too long."), ("Look at the struct home view.", "Look at the struct HomeView."),
            ("Add a case to the dark mode enum.", "Add a case to the DarkMode enum."), ("Open home view dot swift.", "Open HomeView.swift."),
            ("Open index dot ts.", "Open index.ts."), ("Put it in dictation controller.", "Put it in DictationController."),
            ("Open dictation controller and look.", "Open DictationController and look."), ("Refactor the pump relay driver.", "Refactor the PumpRelayDriver."),
            ("The search index component is slow.", "The SearchIndex component is slow."), ("Make a class called last word.", "Make a class called LastWord."),
            ("The zadarma client is slow.", "The ZadarmaClient is slow."), ("The last word dot py script.", "The last-word.py script."),
            ("Rename the dictation controller.", "Rename the DictationController."), ("The error is in audio ring buffer.", "The error is in AudioRingBuffer."), ("The home page struct needs a title.", "The HomePage struct needs a title."),
            ("DictationController is slow.", "DictationController is slow."),
        ]
        for (said, wanted) in pointed {
            let got = crowded.apply(to: said).text
            check("L13: \u{201C}\(said)\u{201D} points at a name", got == wanted, got)
        }
        // Pointed at once, it is meant for the rest of the dictation.
        let twice = crowded.apply(to: "Open dictation controller. The dictation controller is too long.").text
        check("L13: a name that was pointed at stays a name in the same dictation", twice == "Open DictationController. The DictationController is too long.", twice)
    }

    // MARK: L17, L61: taken back

    static let snippets = [
        Snippet(phrase: "my work address", text: "Harbor Lane 4\nPier 2"), Snippet(phrase: "my phone number", text: "555 0100"),
        Snippet(phrase: "standup template", text: "Yesterday:"), Snippet(phrase: "clipboard notes", text: "Notes:\n{clipboard}"),
    ]

    private static func takenBack(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        let settings = model.settings
        desk.store.personal.save(snippets)
        settings.cleanupEnabled = false
        let tools = DictationTools(
            store: desk.store, settings: settings, models: desk.models, transcriber: model.transcriber, cleaner: model.cleaner)
        func result(_ said: String) async -> String {
            var draft = Draft(id: UUID().uuidString)
            draft.heard = said
            return await PersonalStep.cleanup(draft, tools).text
        }
        let cases: [(String, String)] = [
            ("Insert my work address. Scratch that. Call me tomorrow.", "Call me tomorrow."),
            ("Send it to insert my work address. Scratch that. Insert my phone number.", "555 0100"),
            ("Send it to insert my work address. Scratch that. I'll pick it up myself.", "I'll pick it up myself."),
            ("Call insert my phone number. Scratch that. Send it to insert my work address.", "Send it to Harbor Lane 4\nPier 2."),
            ("See you at five. Insert my work address.", "See you at five. Harbor Lane 4\nPier 2."),
        ]
        // "Scratch that" is part of cleanup. The model is not loaded here.
        settings.cleanupEnabled = true
        defer { settings.cleanupEnabled = false }
        for (said, wanted) in cases {
            let got = await result(said)
            check("L17, L61: \u{201C}\(said)\u{201D}", got == wanted, got)
        }
        // Taken back or not meant in another way: nothing private may come out.
        let private_ = [
            "Hello Bram. Insert my work address. Never mind. See you.", "Insert my work address. Scratch that.", "Insert my work address, no, never mind.", "Send it to insert my work address, no wait, to the office.",
            "Insert my work address, sorry, I will send it later.", "Insert my work address, I mean the old one.", "Don't insert my work address.",
            "Do not insert my work address there.", "Never insert my work address in a chat.", "How do I insert my work address?",
            "Can you insert my work address?", "I want to insert my work address.", "You should insert my work address.", "Did you insert my work address?",
            "It will insert my work address by itself.", "They insert my work address every time.", "Please do not insert my phone number.",
            "Why does it insert my phone number?", "Insert my phone number, actually leave it out.", "I tried to insert my work address.",
            "Insert my work address, or rather the old one.", "Sotto can insert my work address.", "Say insert my work address to try it.",
        ]
        for said in private_ {
            let got = await result(said)
            check("L17: nothing is filled in for \u{201C}\(said)\u{201D}", !got.contains("Harbor") && !got.contains("555"), got)
        }
        for (said, wanted) in [
            ("Please insert my work address", "Please Harbor Lane 4\nPier 2"), ("My number is insert my phone number", "My number is 555 0100"),
            ("Call me on insert my phone number tomorrow", "Call me on 555 0100 tomorrow"), ("Hi, insert my work address and insert my phone number", "Hi, Harbor Lane 4\nPier 2 and 555 0100"),
        ] {
            let got = await result(said)
            check("L17: \u{201C}\(said)\u{201D} is still filled in", got == wanted, got)
        }
        settings.setOn(.cleanupTakeBack, false)
        let off = await result("Insert my work address. Scratch that. Call me tomorrow.")
        check("L17: without \u{201C}scratch that\u{201D} the words stay, and the address stays out", off == "Insert my work address. Scratch that. Call me tomorrow.", off)
        settings.setOn(.cleanupTakeBack, Feature.cleanupTakeBack.isOnByDefault)
    }

    // MARK: L16: no network, nothing written

    @discardableResult
    static func shell(_ arguments: [String], in folder: URL, isLazy: Bool = false) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=Robin", "-c", "user.email=robin@example.com", "-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = folder
        process.environment = ["HOME": folder.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_NO_LAZY_FETCH": isLazy ? "0" : "1", "GIT_OPTIONAL_LOCKS": "0"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Every file below a folder, with its size and date.
    private static func listing(_ folder: URL) -> [String: String] {
        var result: [String: String] = [:]
        for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) ?? FileManager.DirectoryEnumerator() {
            let about = try? FileManager.default.attributesOfItem(atPath: file.path)
            result[file.path] = "\(about?[.size] ?? 0) \((about?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
        return result
    }

    private static func network(_ check: SafetyTests.Check) async {
        guard ProjectReader.hasGit else { return check("L16: git is there", false, "") }
        let folder = Paths.root.appendingPathComponent("partial", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = (0..<40).map { "line \($0) of the pump\n" }.joined()
        guard let origin = try? PersonalTests.makeProject(
            folder, name: "origin", files: ["pump.swift": "final class PumpDriver {}\n" + text, "README.md": "# Pump\n"], subjects: ["Add the pump"])
        else { return check("L16: a made-up project", false, "") }
        shell(["mv", "pump.swift", "relay.swift"], in: origin)
        try? ("final class PumpDriver {}\n// moved\n" + text).write(to: origin.appendingPathComponent("relay.swift"), atomically: true, encoding: .utf8)
        shell(["commit", "-qam", "Move the pump"], in: origin)
        shell(["config", "uploadpack.allowFilter", "true"], in: origin)
        shell(["config", "uploadpack.allowAnySHA1InWant", "true"], in: origin)
        shell(["clone", "-q", "--filter=blob:none", "file://" + origin.path, "clone"], in: folder, isLazy: true)
        let clone = folder.appendingPathComponent("clone", isDirectory: true)
        func missing() -> Int { shell(["rev-list", "--objects", "--all", "--missing=print"], in: clone).split(separator: "\n").filter { $0.hasPrefix("?") }.count }
        // A program the project's own settings would start for signed commits.
        shell(["config", "log.showSignature", "true"], in: clone)
        let before = missing()
        let files = listing(clone)
        guard let repo = ProjectReader.repos(in: [clone]).first else { return check("L16: the clone is found", false, "") }
        let raw = await Task.detached { ProjectReader.read(repo) }.value
        check("L16: reading a project fetches nothing", before > 0 && missing() == before, "\(before) missing before, \(missing()) after")
        check("L16: and still sees its commits and files", raw.subjects.contains("Move the pump") && raw.files.contains("relay.swift"), "\(raw.subjects), \(raw.files)")
        check("L16: and writes nothing", listing(clone) == files, "\(files.count) files")
    }

    // MARK: L14, L15, L22, L67: the learner and the counting

    /// The longest time the main thread did not answer.
    final class Pulse {
        private(set) var longest = 0.0
        private var last = Date()
        private var task: Task<Void, Never>?
        @MainActor func start() {
            last = Date()
            longest = 0
            task = Task { @MainActor [weak self] in
                while !Task.isCancelled, let self {
                    self.longest = max(self.longest, Date().timeIntervalSince(self.last))
                    self.last = Date()
                    try? await Task.sleep(nanoseconds: 2_000_000)
                }
            }
        }
        @MainActor func stop() -> Double {
            task?.cancel()
            return max(longest, Date().timeIntervalSince(last))
        }
    }

    private static func learner(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        let (store, settings) = (desk.store, model.settings)
        settings.cleanupEnabled = false
        var random = SearchSample.Random(state: 11)
        let words = ordinary.flatMap(Snippets.words)
        // A long history, all in one go: a row at a time would take the disk a while.
        _ = try? store.db.exec("BEGIN")
        for index in 0..<400 {
            let id = "long-\(index)"
            _ = try? store.beginRecording(id: id, targetApp: nil, audioFile: "none")
            let text = (0..<Int.random(in: 60...90, using: &random)).map { _ in words[Int.random(in: 0..<words.count, using: &random)] }.joined(separator: " ")
            store.update(id) {
                $0.rawText = text
                $0.status = .done
                $0.createdAt = Date().addingTimeInterval(-Double(index) * 3_600)
            }
        }
        _ = try? store.db.exec("COMMIT")
        store.saveTerms((0..<300).map { VocabularyTerm(text: "Quillon\($0) number", source: .manual) } + [VocabularyTerm(text: "word", source: .manual)])

        // The first dictation after an update.
        desk.hears(["one word"])
        let pulse = Pulse()
        pulse.start()
        await desk.dictate()
        await desk.settle()
        let fit = store.runs[store.items.first { $0.rawText == "one word" }?.id ?? ""]?.ms?["fit"] ?? 9_999
        check("L22, L67: the first dictation after an update is not held up by counting", fit < 300, "fit took \(fit) ms")
        await store.personal.seedUses()
        check("L22, L67: the long history is counted on the side", (store.personal.uses.values.map(\.said).max() ?? 0) > 100, "")
        let stood = pulse.stop()
        check("L22, L67: and the app goes on answering", stood < 0.6, String(format: "%.0f ms", stood * 1_000))

        let learner = QuietLearner(store: store, settings: settings, project: ProjectContext(settings: settings, personal: store.personal)) { false }
        settings[.learnsFromOthers] = .no
        pulse.start()
        await learner.run()
        let gap = pulse.stop()
        check("L14: looking for new words never holds the main thread", gap < 0.6, String(format: "%.0f ms at most", gap * 1_000))

        // L15
        let personal = store.personal
        func word(_ text: String) -> Proposal { Proposal(kind: .word, text: text, from: "Said 5 times in Sotto") }
        personal.addQuietly(word("Zadarma"))
        guard let added = store.terms.first(where: { $0.text == "Zadarma" }) else { return check("L15: a word added by itself", false, "") }
        store.removeTerms([added.id])
        store.undoRemoving()
        personal.propose([word("Zadarma")])
        check("L15: a delete that was undone says nothing", store.terms.contains { $0.text == "Zadarma" } && !personal.declined.contains("word:zadarma"), "")
        store.removeTerms([added.id])
        store.finishRemoving()
        personal.addQuietly(word("Zadarma"))
        personal.propose([word("Zadarma")])
        check("L15: a deleted word is not added or offered again", !store.terms.contains { $0.key == "zadarma" } && !personal.proposals.contains { $0.text == "Zadarma" },
            "\(personal.proposals.map(\.text))")
        store.saveTerms([VocabularyTerm(text: "Zadarma", source: .manual)])
        store.deleteTerms(Set(store.terms.filter { $0.text == "Zadarma" }.map(\.id)))
        personal.propose([word("Zadarma")])
        check("L15: until the owner types it in again", personal.proposals.contains { $0.text == "Zadarma" }, "")
        // Through a fix in another app.
        for _ in 0..<2 { _ = store.note([.init(heard: "tresoritt", wanted: "Tresorit")], isEveryday: English.isEverydayWord) }
        if let fix = store.fixes.first(where: { $0.wanted == "Tresorit" }) { store.undo(fix.id) }
        personal.addQuietly(word("Tresorit"))
        check("L15: a word taken out as a fix is not added again", !store.terms.contains { $0.text == "Tresorit" }, "")
    }

    // MARK: L18, L19: misheard forms

    private static func forms(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        let (store, personal) = (desk.store, desk.store.personal)
        model.settings.cleanupEnabled = false
        let kedi = VocabularyTerm(text: "Kedi", aliases: ["ready", "keti"], source: .manual, fixCase: true)
        store.saveTerms([kedi])
        desk.hears(["we are ready to go", "is it ready"])
        for _ in 0..<2 {
            await desk.dictate()
            await desk.settle()
        }
        for item in store.items { desk.controller.saveEdit(item.id, text: item.deliveredText.replacingOccurrences(of: "Kedi", with: "ready")) }
        let now = store.terms.first
        check("L18: a form that proved wrong twice is gone for good, and the word is still listened for",
            now?.aliases == ["keti"] && Listening.heard(store, model.settings).contains { $0.id == kedi.id }, "\(now?.aliases ?? [])")
        personal.startAgain(kedi.id)
        check("L18: Listen Again does not bring it back", VocabularyText.apply(store.terms, to: "ready with keti") == "ready with Kedi", "")
        personal.propose([Proposal(kind: .spelling, text: "Kedi", aliases: ["Ready"], from: "x")])
        check("L18: and nothing offers it again", personal.proposals.isEmpty, "\(personal.proposals.map(\.aliases))")
        let other = VocabularyTerm(text: "Kedi app", source: .manual)
        store.saveTerms([other])
        store.joinTerms([kedi.id, other.id], into: other.id)
        check("L18: nor does a join", store.terms.first { $0.id == other.id }?.aliases.contains("ready") == false, "")
        store.finishRemoving()

        let kasja = VocabularyTerm(text: "Kasja", source: .manual, kind: .person)
        store.saveTerms([kasja])
        personal.propose([Proposal(kind: .spelling, text: "Kasja", aliases: ["Kasia"], from: "x")])
        if let one = personal.proposals.first(where: { $0.text == "Kasja" }) { personal.decline(one) }
        personal.propose([Proposal(kind: .spelling, text: "Kasja", aliases: ["Kasia", "Katja"], from: "x")])
        check("L19: a refused form does not come back with another one", personal.proposals.first { $0.text == "Kasja" }?.aliases == ["Katja"], "\(personal.proposals.map(\.aliases))")
        if let one = personal.proposals.first(where: { $0.text == "Kasja" }) { personal.accept(one) }
        check("L19: a yes adds only the other one", store.terms.first { $0.id == kasja.id }?.aliases == ["Katja"], "")
        _ = store.note([.init(heard: "Kasjah", wanted: "Kasja Berg")], isEveryday: English.isEverydayWord)
        store.saveTerms([VocabularyTerm(text: "Kasja Berg", source: .manual)])
        if let fix = store.fixes.first(where: { $0.heard == "Kasjah" }) { store.decline(fix.id) }
        personal.propose([Proposal(kind: .spelling, text: "Kasja Berg", aliases: ["Kasjah"], from: "x")])
        check("L19: a pair refused as a fix is refused here too", !personal.proposals.contains { $0.text == "Kasja Berg" }, "")
        personal.propose([Proposal(kind: .spelling, text: "Kedi app", aliases: ["zappy", "sappy"], from: "x")])
        if let one = personal.proposals.first(where: { $0.text == "Kedi app" }) {
            personal.decline(one)
            personal.allowAgain(one)
        }
        check("L19: a Never can still be taken back", personal.proposals.contains { $0.text == "Kedi app" && $0.aliases == ["zappy", "sappy"] }
            && !personal.declined.contains { $0.contains("zappy") }, "")
    }

    // MARK: L20: Take It Out

    private static func takeOut(_ model: AppModel, _ check: SafetyTests.Check) {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        let (store, personal) = (desk.store, desk.store.personal)
        personal.addQuietly(Proposal(kind: .word, text: "Zadarma", from: "x"))
        guard let one = personal.proposals.first else { return check("L20: a word added by itself", false, "") }
        personal.decline(one)
        let gone = !store.terms.contains { $0.text == "Zadarma" }
        personal.allowAgain(one)
        if let back = personal.proposals.first(where: { $0.text == "Zadarma" }) { personal.accept(back) }
        check("L20: Undo and Keep leave the word in the Directory", gone && store.terms.filter { $0.text == "Zadarma" }.count == 1, "\(store.terms.map(\.text))")
        store.finishRemoving()
        check("L20: also after the undo time", store.terms.contains { $0.text == "Zadarma" }, "")

        personal.addQuietly(Proposal(kind: .word, text: "Ilse", from: "x"))
        guard var person = store.terms.first(where: { $0.text == "Ilse" }), let two = personal.proposals.first(where: { $0.text == "Ilse" })
        else { return check("L20: a name added by itself", false, "") }
        person.kind = .person
        person.updateVoice { $0.add([VoiceSample(print: VoiceTests.voice(1), seconds: 30, source: .call)]) }
        store.saveTerms([person])
        personal.decline(two)
        check("L20: an entry the owner has worked on since stays", store.terms.contains { $0.id == person.id && $0.knowsVoice } && !personal.proposals.contains { $0.id == two.id }, "")
    }

    // MARK: L23: teaching

    private static func teaching(_ model: AppModel, _ check: SafetyTests.Check) {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        let store = desk.store
        store.saveTerms([VocabularyTerm(text: "Siobhan", aliases: ["Shivawn"], kind: .person), VocabularyTerm(text: "Bram Osterhout", kind: .person)])
        func teach(_ said: String, _ wrong: String, _ right: String) -> String {
            let id = UUID().uuidString
            _ = try? store.beginRecording(id: id, targetApp: nil, audioFile: "none")
            store.update(id) {
                $0.rawText = said
                $0.status = .done
            }
            let teaching = Teaching(store: store, controller: desk.controller)
            teaching.begin(selected: wrong)
            teaching.right = right
            teaching.save()
            return store.item(id)?.deliveredText ?? ""
        }
        let fixed = teach("Siobhan will call Marek.", "Siobhan", "Shivani")
        check("L23: another entry's name is not replaced from now on",
            fixed == "Shivani will call Marek." && VocabularyText.apply(store.terms, to: "Siobhan will call.") == "Siobhan will call."
                && store.terms.contains { $0.text == "Shivani" }, fixed)
        _ = teach("Shivawn is late.", "Shivawn", "Shivani")
        _ = teach("Osterhout is late.", "Osterhout", "Osterholt")
        check("L23: nor one of its spellings, nor a part of a person's name",
            VocabularyText.apply(store.terms, to: "Shivawn and Osterhout") == "Siobhan and Osterhout", VocabularyText.apply(store.terms, to: "Shivawn and Osterhout"))
        _ = teach("Ask zadarmer.", "zadarmer", "Zadarma")
        check("L23: a word that belongs to nobody still becomes a rule", VocabularyText.apply(store.terms, to: "zadarmer") == "Zadarma", "")
    }

    // MARK: L68, L72

    private static func names(_ check: SafetyTests.Check) {
        func made(_ stem: String, _ count: Int) -> [String] {
            (0..<count).map { stem + String(UnicodeScalar(UInt8(97 + $0 / 26))) + String(UnicodeScalar(UInt8(97 + $0 % 26))) + "x" }
        }
        let (screen, project) = (made("Zorv", 40), made("Quilb", 80))
        let entries = Set(NameFinder(terms: [], extra: screen + project).entries.map(\.term.text))
        check("L68: names on screen leave the project its places", entries.isSuperset(of: screen + project), "\(entries.count) of 120")
        let mixed = Array(repeating: "window", count: 60) + project
        check("L68: plain words take no place", Set(NameFinder(terms: [], extra: mixed).entries.map(\.term.text)).isSuperset(of: project), "")
    }

    private static func clipboard(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        desk.store.personal.save(snippets)
        model.settings.cleanupEnabled = false
        PersonalStep.clipboard = { nil }
        defer { PersonalStep.clipboard = PersonalStep.system }
        desk.hears(["Clipboard notes."])
        await desk.dictate()
        await desk.settle()
        check("L72: a clipboard that may not be read leaves its mark, not a hole", desk.pasted.map(\.text) == ["Notes:\n{clipboard}"], "\(desk.pasted.map(\.text))")
    }

    // MARK: L64: two dictations in one chat message

    private static func chat(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        let settings = model.settings
        settings.cleanupEnabled = false
        let tools = DictationTools(
            store: desk.store, settings: settings, models: desk.models, transcriber: model.transcriber, cleaner: model.cleaner)
        /// What a second dictation looks like behind the first, in a field that can be read.
        func second(_ first: String, _ next: String, between: String = "", app: String = "com.tinyspeck.slackmacgap", profile: AppProfile = AppGroup.chat.start) async -> String {
            func draft(_ text: String, _ app: String) async -> Draft {
                var draft = Draft(id: UUID().uuidString)
                draft.heard = text
                draft.context = DictationContext(bundleID: app, appKind: .chat)
                draft.context.profile = profile
                return await PersonalStep.cleanup(draft, tools)
            }
            let one = await PersonalStep.deliver(await draft(first, "com.tinyspeck.slackmacgap"), tools)
            var focus = ContextReader.Focus()
            focus.around.kind = .text
            (focus.around.before, focus.around.after) = (one.text + between, "")
            return one.text + between + FitStep.fit(await draft(next, app).text, focus, await draft(next, app), tools)
        }
        for (first, next, wanted) in [
            ("I'll send the report tonight.", "Can you check the numbers before that?", "I'll send the report tonight. Can you check the numbers before that?"),
            ("Let's meet at 5 PM.", "Bring the slides.", "Let's meet at 5 PM. Bring the slides"),
            ("On my way.", "Two minutes.", "On my way. Two minutes"),
            ("Really?", "Sure.", "Really? Sure"),
            ("See you at 5 p.m.", "Bring tape.", "See you at 5 p.m. Bring tape"),
        ] {
            let got = await second(first, next)
            check("L64: \u{201C}\(first)\u{201D} and \u{201C}\(next)\u{201D} stay two sentences", got == wanted, got)
        }
        let spaced = await second("On my way.", "Two minutes.", between: " ")
        check("L64: with a space typed behind it the next one still begins with its capital", spaced == "On my way Two minutes", spaced)
        let typed = await second("On my way.", "At the station.", between: " to work and then")
        check("L64: behind words the owner typed a sentence goes on", typed == "On my way to work and then at the station", typed)
        let elsewhere = await second("On my way.", "At the station.", app: "com.hnc.Discord")
        check("L64: and in another app nothing is remembered", elsewhere == "On my way at the station", elsewhere)
        let kept = await second("On my way.", "Two minutes.", profile: AppProfile())
        check("L64: with the period kept nothing is added", kept == "On my way. Two minutes.", kept)
        let code = await second("On my way.", "npm run build --watch")
        check("L64: a command gets no period in front", !code.contains(". npm"), code)
    }

    // MARK: L21, L24

    private static func places(_ model: AppModel, _ check: SafetyTests.Check) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        func guarded(_ path: String, _ folders: [String] = ["Developer"]) -> Bool {
            func url(_ path: String) -> URL { path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path) }
            return ProjectReader.isGuarded(url(path), folders.map(url))
        }
        check("L21: places macOS asks about are left alone",
            ["Documents", "Documents/work/app/.git", "Desktop/x", "Downloads/x", "Library/Mobile Documents/com~apple~CloudDocs/x", "Library/CloudStorage/Box/x", "/Volumes/Disk/x"]
                .allSatisfy { guarded($0) }, "")
        check("L21: also when the whole home folder was added", guarded("Documents/work", [""]) , "")
        check("L21: unless a folder in there was added",
            !guarded("Documents/work/app", ["Documents/work"]) && guarded("Documents/private", ["Documents/work"]) && !guarded("/Volumes/Disk/code/x", ["/Volumes/Disk/code"])
                && !guarded("Developer/app") && !guarded("DocumentsOld/x"), "")
        // A checkout whose project is in one of them.
        let folder = Paths.root.appendingPathComponent("linked", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("app"), withIntermediateDirectories: true)
        try? "gitdir: /Volumes/Nowhere/app/.git/worktrees/app\n".write(to: folder.appendingPathComponent("app/.git"), atomically: true, encoding: .utf8)
        check("L21: a checkout does not lead there", ProjectReader.repos(in: [folder]).isEmpty, "")

        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        let (settings, personal) = (model.settings, desk.store.personal)
        settings[.projectChoice] = "/tmp/clients/quokka-gmbh"
        let context = ProjectContext(settings: settings, personal: personal)
        let moved = context.choice == .fixed("/tmp/clients/quokka-gmbh")
        context.choice = .fixed("/tmp/clients/wombat-gmbh")
        let readable = settings.defaults.dictionaryRepresentation().values.contains { value in
            let text = (value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
            return text.contains("quokka") || text.contains("wombat")
        }
        personal.reload()
        check("L24: the chosen project is kept sealed, not in the preferences", moved && !readable && personal.projectChoice == "/tmp/clients/wombat-gmbh", "")
    }

    // MARK: T57, T78, T65, T82: the third review

    /// The texts between typographic quotes.
    static func quoted(_ text: String) -> [String] {
        text.components(separatedBy: "\u{201C}").dropFirst().compactMap { $0.components(separatedBy: "\u{201D}").first }
    }

    private static func third(_ check: SafetyTests.Check) {
        let words = ProjectWords(
            project: "harbor", types: ["DictationController", "RequestHandler", "CrewScheduler", "MainView", "CaseManager", "DataModel", "PriceList", "LastWord", "PumpController"],
            isEveryday: English.isEverydayWord)
        for (said, wanted) in [
            ("Open the dictation controller.", "Open the DictationController."), ("Look at the request handler and tell me why it fails.", "Look at the RequestHandler and tell me why it fails."),
            ("Fix the bug in the dictation controller.", "Fix the bug in the DictationController."), ("Go to the crew scheduler.", "Go to the CrewScheduler."),
            ("Look at request handler.", "Look at RequestHandler."), ("Edit the crew scheduler so that it starts on Monday.", "Edit the CrewScheduler so that it starts on Monday."),
            ("Rename the request handler, please.", "Rename the RequestHandler, please."), ("Open the request handler file.", "Open the RequestHandler file."),
        ] {
            let got = words.apply(to: said).text
            check("T57, T78: \u{201C}\(said)\u{201D} means the type", got == wanted, got)
        }
        let plain = [
            "Open the main view.", "Look at the data model.", "Go to the case manager.", "In the price list it says four euros.", "Look at the last word.",
            "The pump controller is broken.", "I bought a pump controller.", "Open the pump controller box.", "In the main view there is nothing.",
            "She works in the case manager team.", "Look at the pump controller cable.", "We need a request handler.", "Go to the last word.", "Open the price list.",
        ].filter { words.apply(to: $0).text != $0 }
        check("T57: things people talk about stay words after the same verbs", plain.isEmpty, "\(plain)")
        let hint = quoted(Review.howToTry(.projectWords) ?? "")
        check("T57, T78: what the page tells the owner to say works", !hint.isEmpty && hint.allSatisfy { words.apply(to: $0).text.contains("DictationController") }, "\(hint)")

        // T65: what is said about it is what `QuietLearner` does.
        let line = Feature.quietLearning.line
        check("T65: the page says what is read and what is added without asking",
            ["Wispr Flow", "Claude Code", "three times", "taken out"].allSatisfy(line.contains), line)

        // T82
        for (said, wanted) in [
            ("Ship it to insert my work address. Leave it at the front desk.", "Ship it to Harbor Lane 4\nPier 2. Leave it at the front desk."),
            ("The address is insert my work address. No need to call first.", "The address is Harbor Lane 4\nPier 2. No need to call first."),
            ("Call me on insert my phone number. Actually, after five is best.", "Call me on 555 0100. Actually, after five is best."),
            ("Send it to insert my work address. Sorry for the short notice.", "Send it to Harbor Lane 4\nPier 2. Sorry for the short notice."),
            ("My number is insert my phone number! Wait for the tone.", "My number is 555 0100! Wait for the tone."),
            ("Write to insert my work address. Not that it matters much.", "Write to Harbor Lane 4\nPier 2. Not that it matters much."),
            ("It goes to insert my work address. Undo the straps first.", "It goes to Harbor Lane 4\nPier 2. Undo the straps first."),
            ("Reach me on insert my phone number. I mean it, any time.", "Reach me on 555 0100. I mean it, any time."),
            ("Bring it to insert my work address. No one is there before nine.", "Bring it to Harbor Lane 4\nPier 2. No one is there before nine."),
        ] {
            let got = Snippets.expand(said, snippets)
            check("T82: the next sentence is no change of mind: \u{201C}\(said)\u{201D}", got == wanted, got)
        }
        for said in [
            "Insert my work address. No.", "Insert my work address. Wait, no.", "Insert my work address. No, the office.", "Insert my work address. Forget it.",
            "Insert my phone number. Never mind. See you.", "Insert my phone number. Actually, no.", "Insert my phone number. Sorry, no, leave it.",
            "Insert my work address. Wait, that is the old one.", "Insert my work address, no, the office.", "Insert my phone number. Scratch that.",
        ] { check("T82: this one is: \u{201C}\(said)\u{201D}", Snippets.expand(said, snippets) == said, Snippets.expand(said, snippets)) }
    }

    // MARK: Names the owner changes back

    private static func changedBack(_ model: AppModel, _ check: SafetyTests.Check) {
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        let personal = desk.store.personal
        personal.projectWords = crowded
        func words() -> ProjectWords {
            var words = crowded
            let known = personal.projectNames["crowd"]
            (words.allowed, words.refused) = (known?.allowed ?? [], known?.refused ?? [])
            return words
        }
        personal.edited(from: "Look at the LastWord class.", to: "Look at the last word class.", heard: "look at the last word class")
        check("L13: a name changed back stays words from then on", words().apply(to: "The last word class.").text == "The last word class.", "")
        personal.edited(from: "The dictation controller is slow.", to: "The DictationController is slow.", heard: "the dictation controller is slow")
        check("L13: a name the owner wrote is written from then on",
            words().apply(to: "The dictation controller stops.").text == "The DictationController stops." && words().apply(to: "The home view is full.").text == "The home view is full.", "")
        personal.edited(from: "The DictationController stops.", to: "The controller stops.", heard: "x")
        check("L13: a reworded text teaches nothing", personal.projectNames["crowd"]?.refused == ["LastWord"], "")
        personal.reload()
        check("L13: both outlast a restart", personal.projectNames["crowd"]?.allowed == ["DictationController"], "")
    }
}
