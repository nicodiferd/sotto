import AppKit
import Carbon.HIToolbox
import Foundation
import SwiftUI

/// `--selftest --only cursor`: the rules of the cursor lane, without a window
/// or a clipboard. `LandingTests` has the rest.
@MainActor
enum CursorTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        fits(check)
        sendWords(check)
        names(check)
        reading(check)
        await fixes(model, check)
        watching(check)
        keys(check)
        probe(check)
        CursorReviewTests.rules(model, check)
    }

    /// `--only cursor --snapshot <dir>`: the settings, as they come and with everything there can be.
    static func snapshots(_ model: AppModel, to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings = model.settings
        for isFull in [false, true] {
            settings.setOn(.cursorSendWords, isFull)
            settings[.sendWordsApps] = isFull ? ["com.example.chat"] : []
            for dark in [false, true] {
                let view = Form {
                    OutputSection(isLimited: isFull)
                }
                .formStyle(.grouped).environmentObject(settings).environmentObject(model.permissions)
                SelfTest.render(
                    AnyView(view), size: NSSize(width: 560, height: isFull ? 520 : 400),
                    to: folder.appendingPathComponent("cursor-settings\(isFull ? "-all" : "")-\(dark ? "dark" : "light").png"), dark: dark)
            }
        }
        settings.setOn(.cursorSendWords, false)
        settings.reset(.sendWordsApps)
    }

    // MARK: Fitting

    /// Before, dictated, after, expected. `|` in the last one marks nothing: it is the inserted text alone.
    typealias Case = (before: String, said: String, after: String, wanted: String)

    private static let cases: [Case] = [
        // An empty field, and the start of a line.
        ("", "See you tomorrow.", "", "See you tomorrow."),
        ("Hi Priya,\n", "See you tomorrow.", "", "See you tomorrow."),
        ("Hi Priya,\n\n", "The roof is done.", "\n\nBest", "The roof is done."),
        ("   ", "See you tomorrow.", "", "See you tomorrow."),
        // After a sentence.
        ("It works.", "See you tomorrow.", "", " See you tomorrow."),
        ("It works. ", "See you tomorrow.", "", "See you tomorrow."),
        ("Really?", "See you tomorrow.", "", " See you tomorrow."),
        ("Great!", "See you tomorrow.", "", " See you tomorrow."),
        ("Wait\u{2026}", "There it is.", "", " There it is."),
        ("She said \"it works.\"", "Then we left.", "", " Then we left."),
        ("(It works.)", "Then we left.", "", " Then we left."),
        ("It works.  ", "See you tomorrow.", "", "See you tomorrow."),
        // In the middle of a sentence.
        ("I think", "We should wait.", "", " we should wait."),
        ("I think ", "We should wait.", "", "we should wait."),
        ("Bring the tables, ", "The awning and the signs.", "", "the awning and the signs."),
        ("Bring the tables,", "The awning.", "", " the awning."),
        ("first this; ", "Then that.", "", "then that."),
        ("The roof (", "The green one", ")", "the green one"),
        ("The roof (the green one)", "Is done.", "", " is done."),
        ("two tables & ", "Four chairs.", "", "four chairs."),
        ("a plan \u{2013} ", "The second one.", "", "the second one."),
        ("Use a tool, e.g. ", "The small one.", "", "the small one."),
        ("apples vs. ", "The other ones.", "", "the other ones."),
        ("about 20 ", "People are coming.", "", "people are coming."),
        ("I think ", "A van is enough.", "", "a van is enough."),
        ("hey", "How are you?", "", " how are you?"),
        // Words that keep their capital.
        ("I think ", "I should go.", "", "I should go."),
        ("I think ", "I'm late.", "", "I'm late."),
        ("I think ", "I\u{2019}ll wait.", "", "I\u{2019}ll wait."),
        ("we meet ", "Monday at nine.", "", "Monday at nine."),
        ("ask ", "Priya about it.", "", "Priya about it."),
        ("ask ", "Priya's brother.", "", "Priya's brother."),
        ("we use ", "Harborline for that.", "", "Harborline for that."),
        ("the ", "API is down.", "", "API is down."),
        ("open ", "GitHub first.", "", "GitHub first."),
        ("it is in ", "Italian and French.", "", "Italian and French."),
        ("we go to ", "Paris in June.", "", "Paris in June."),
        ("on my ", "iPhone it works.", "", "iPhone it works."),
        ("then ", "Marek calls back.", "", "Marek calls back."),
        // Text goes on behind the cursor.
        ("I think ", "We should wait.", " until Friday.", "we should wait"),
        ("I think ", "We should wait.", "until Friday.", "we should wait "),
        ("Bring ", "Two tables.", ", the awning and signs", "two tables"),
        ("Bring ", "Two tables.", ".", "two tables"),
        ("Bring ", "Two tables.", " and signs.", "two tables"),
        ("", "Two tables.", " and signs.", "Two tables"),
        ("Is it ", "Ready?", "?", "ready"),
        ("Is it ", "Ready!", ")", "ready!"),
        ("It works. ", "See you tomorrow.", " Best, Robin", "See you tomorrow."),
        ("It works. ", "See you tomorrow.", "Best, Robin", "See you tomorrow. "),
        ("", "The roof is done.", "The van is not.", "The roof is done. "),
        ("I think ", "We should wait.", "\nNext line", "we should wait."),
        ("I think ", "We should wait.", "   \nNext line", "we should wait."),
        ("I think ", "We leave at 5 p.m.", " today", "we leave at 5 p.m."),
        ("Bring tables, ", "Two chairs, etc.", " to the hall", "two chairs, etc."),
        ("I think ", "Well...", " maybe", "well..."),
        ("One. ", "First this. Then that.", " and more", "First this. Then that"),
        ("so ", "First this. Then that.", " and more", "first this. Then that"),
        // A selection is gone by then: only its surroundings count.
        ("Take the ", "Other.", " one", "other"),
        ("Take the ", "Other.", "one", "other "),
        ("Take the", "Other.", "one", " other "),
        ("Take the", "Red.", " one", " Red"),
        // Openers, closers and signs take no space.
        ("(", "See the plan.", ")", "See the plan."),
        ("see (", "The plan.", ")", "the plan"),
        ("\u{201C}", "Never again.", "\u{201D}", "Never again."),
        ("\"", "Never again.", "\"", "Never again."),
        ("he said \"", "Never again", "\"", "Never again"),
        ("he said \"never\"", "And left.", "", " and left."),
        ("it costs $", "20 more", "", "20 more"),
        ("ping @", "Robin", "", "Robin"),
        ("#", "Garden", "", "Garden"),
        ("well-", "Known", "", "Known"),
        ("and/", "Or", "", "or"),
        ("100%", "Sure.", "", " sure."),
        ("wait", ", and then", "", ", and then"),
        ("wait", "!", "", "!"),
        // Lists, headings, quotes and ticks are the start of something.
        ("- ", "Two tables.", "", "Two tables."),
        ("* ", "Two tables.", "", "Two tables."),
        ("\u{2022} ", "Two tables.", "", "Two tables."),
        ("1. ", "Two tables.", "", "Two tables."),
        ("12) ", "Two tables.", "", "Two tables."),
        ("- [ ] ", "Two tables.", "", "Two tables."),
        ("- [x] ", "Two tables.", "", "Two tables."),
        ("## ", "Two tables", "", "Two tables"),
        ("> ", "Two tables.", "", "Two tables."),
        ("// ", "Two tables.", "", "Two tables."),
        ("-", "Two tables.", "", " Two tables."),
        ("Shopping\n- ", "Two tables.", "\n- signs", "Two tables."),
        // Nobody can tell.
        ("Subject: ", "The roof.", "", "The roof."),
        ("Subject:", "The roof.", "", " The roof."),
        ("nice \u{1F600}", "The roof.", "", " The roof."),
        // Code, paths, addresses and several lines stay as they are.
        ("run ", "npm run build --watch", " now", "npm run build --watch"),
        ("open", "~/notes/plan.md", "", " ~/notes/plan.md"),
        ("see", "https://example.com/plan", "please", " https://example.com/plan "),
        ("mail", "robin@example.com", "now", " robin@example.com "),
        ("in", "DictationController", "it", " DictationController "),
        ("in", "user_id", "it", " user_id "),
        ("I think", "First line.\nSecond line.", "until", " First line.\nSecond line. "),
        ("I think", "Use `git status` first.", "until", " Use `git status` first. "),
        ("let x = [", "Value.", "];", "Value."),
        ("if (a && b) { ", "Return.", " }", "Return."),
        // Other scripts.
        ("\u{4F60}\u{597D}", "\u{4E16}\u{754C}", "", "\u{4E16}\u{754C}"),
        ("caf\u{E9}", "Is open.", "", " is open."),
        ("", "", "text", ""),
    ]

    private static func fits(_ check: SafetyTests.Check) {
        let terms = [VocabularyTerm(text: "Harborline"), VocabularyTerm(text: "Priya", kind: .person)]
        func fit(_ one: Case, search: Bool = false) -> String {
            CursorFit.fit(one.said, before: one.before, after: one.after, isSearch: search) {
                FitStep.keepsCapital($0, in: one.said, terms: terms, names: ["Marek"])
            }
        }
        let wrong = cases.filter { fit($0) != $0.wanted }
        for one in wrong { print("  fit: [\(one.before)|\(one.after)] \(one.said) -> [\(fit(one))], wanted [\(one.wanted)]") }
        check("\(cases.count) texts fit the place they go to", wrong.isEmpty, "\(wrong.count) wrong")
        check("no full stop in a search field", fit(("", "Greenhouse roof.", "", ""), search: true) == "Greenhouse roof" && fit(("", "Really?", "", ""), search: true) == "Really?", "")
        // Whatever the place, no word is lost or changed.
        func letters(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let places = ["", " ", "word", "word ", "word. ", "(", "- ", "a,", "\n"]
        let changed = cases.map(\.said).filter { said in
            places.contains { before in places.contains { letters(CursorFit.fit(said, before: before, after: $0)) != letters(said) } }
        }
        check("fitting never changes a word", changed.isEmpty, "\(changed.count)")
        let double = cases.filter { one in
            let whole = one.before + fit(one) + one.after
            return whole.contains("  ") && !(one.before + "\u{1}" + one.after).contains("  ")
        }
        check("fitting never makes two spaces", double.isEmpty, "\(double.map(\.said))")
    }

    // MARK: Send it

    private static func sendWords(_ check: SafetyTests.Check) {
        let commands: [(String, String)] = [
            ("Can you check the tests. Send it.", "Can you check the tests."), ("Looks good to me. Press enter.", "Looks good to me."),
            ("Fix the login page. Presenter.", "Fix the login page."), ("Fix the login page. Press center.", "Fix the login page."),
            ("Are you there? Send it", "Are you there?"), ("Run it again! Hit enter.", "Run it again!"), ("Try that. Sent it.", "Try that."),
            ("ship it. press return", "ship it."),
        ]
        let wrong = commands.filter { SendWords.strip($0.0) != $0.1 }
        check("the send words are found and taken out", wrong.isEmpty, "\(wrong.map(\.0))")
        let prose = [
            "Write the mail and send it.", "Type your name, then press enter.", "Please send it.", "Send it.", "Press enter", "She is a good presenter.",
            "If the tests pass, send it.", "You can send it", "Send it to Priya.", "He is the presenter", "We should never press enter.",
            "Add a button that says send it", "The last step is to press enter.", "I already sent it.", "Do not press return.", "", "Let's just send it.",
            "When you are done. Press enter to go on.",
        ]
        let fired = prose.filter { SendWords.strip($0) != nil }
        check("sentences about sending send nothing", fired.isEmpty, "\(fired)")
        func timed(_ text: String, gap: Double) -> [WordTime] {
            let count = WordTime.split(text).count
            var times: [WordTime] = []
            for index in 0..<count {
                let start: Double = Double(index) * 0.3 + (index >= count - 2 ? gap : 0)
                times.append(WordTime(start: start, end: start + 0.28))
            }
            return times
        }
        let text = "check the tests press enter"
        check("a pause sets the command apart, no pause does not",
            SendWords.strip(text, words: timed(text, gap: 0.6)) == "check the tests" && SendWords.strip(text, words: timed(text, gap: 0)) == nil, "")
        let maybe = "if they pass send it"
        check("a condition never sends", SendWords.strip(maybe, words: timed(maybe, gap: 0.9)) == nil, "")
    }

    // MARK: Names on screen

    private static func names(_ check: SafetyTests.Check) {
        let window = [
            "Yesterday Thandiwe Mokoena moved the Quillon release to Friday.", "Deployment finished, 14 pods running, see kubectl logs.",
            "Reply from Oleksandr: the Harborline invoices are fine.", "commit 9f3b2ac71e and token sk-ant-3k2j4h5k",
            "Please unsubscribe from these emails and download the attachments.", "https://example.com/zorblatt?id=xkcdq",
        ]
        let found = ScreenNames.pick(near: ["Hi Oleksandr, about SimpleFIN: "], window: window)
        let all = found.joined(separator: " ")
        check("names and unusual words are picked from the window",
            ["Thandiwe", "Quillon", "kubectl", "Oleksandr", "Harborline", "SimpleFIN"].allSatisfy(all.contains), "\(found)")
        let ordinary = ["yesterday", "deployment", "unsubscribe", "emails", "download", "attachments", "invoices", "running", "9f3b", "3k2j", "zorblatt", "xkcdq", "release"]
        check("everyday words, keys and addresses are not", !ordinary.contains { all.lowercased().contains($0) }, "\(found)")
        check("no name is longer than three words", found.allSatisfy { $0.split(separator: " ").count <= 3 && $0.count <= 60 }, "")
        check("what is near the cursor comes first", found.first == "Oleksandr", found.first ?? "none")
        let consonants = Array("bdfgklmnprstvz"), vowels = Array("aeiou")
        var made: [String] = []
        for index in 0..<200 {
            let letters: [Character] = [
                "Q", vowels[index % 5], consonants[index % 14], vowels[index / 5 % 5], consonants[index / 14 % 14], vowels[index / 7 % 5], "x",
            ]
            made.append(String(letters))
        }
        let many = made.joined(separator: " ")
        let start = Date()
        let limited = ScreenNames.pick(near: [], window: [many])
        check("at most 40 are kept", limited.count == ScreenNames.limit, "\(limited.count), \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        let text = """
            The team walked through the quarterly budget, stopped early, and planned the largest upgrades. Nobody was happier than the gardeners,
            whose cheaper tomatoes were ripening quickly. They're debugging the website and uploading screenshots for the onboarding workflow.
            """
        let odd = ScreenNames.unusual(in: text, isKnown: ScreenNames.isEveryday)
        check("ordinary English has no unusual words", odd.isEmpty, "\(odd)")
    }

    // MARK: Reading a field

    /// A field that only exists here.
    final class FakeNode: FieldNode {
        var strings: [String: String] = [:]
        var numbers: [String: Int] = [:]
        var selected: NSRange?
        var settable: Set<String> = []
        var nodes: [String: FakeNode] = [:]
        var below: [FakeNode] = []
        /// How many questions were asked about its text.
        var textRead = 0
        var allowsPieces = true
        var processID: pid_t?

        init(_ role: String, _ value: String? = nil, cursor: Int? = nil, length: Int = 0, _ more: [String: String] = [:], below: [FakeNode] = []) {
            strings = more.merging(["AXRole": role]) { $1 }
            if let value {
                strings["AXValue"] = value
                numbers["AXNumberOfCharacters"] = value.utf16.count
                selected = NSRange(location: cursor ?? value.utf16.count, length: length)
                settable = ["AXValue", "AXSelectedText", "AXSelectedTextRange"]
            }
            self.below = below
        }

        func string(_ attribute: String) -> String? {
            if attribute == "AXValue" { textRead += 1 }
            return strings[attribute]
        }
        func int(_ attribute: String) -> Int? { numbers[attribute] }
        func range(_ attribute: String) -> NSRange? { attribute == "AXSelectedTextRange" ? selected : nil }
        func text(in range: NSRange) -> String? {
            textRead += 1
            guard allowsPieces, let value = strings["AXValue"], NSMaxRange(range) <= value.utf16.count else { return nil }
            return (value as NSString).substring(with: range)
        }
        func isSettable(_ attribute: String) -> Bool { settable.contains(attribute) }
        func select(_ range: NSRange) -> Bool {
            guard settable.contains("AXSelectedTextRange") else { return false }
            selected = range
            return true
        }
        func node(_ attribute: String) -> FieldNode? { nodes[attribute] }
        var children: [FieldNode] { below }
        func isSame(as other: FieldNode) -> Bool { other as? FakeNode === self }
    }

    private static func reading(_ check: SafetyTests.Check) {
        let text = "We met Kedi at the harbor."
        let field = FakeNode("AXTextArea", text, cursor: 7, length: 4)
        let around = FieldReader.around(field)
        check("the text around the cursor is read",
            around.before == "We met " && around.selection == "Kedi" && around.after == " at the harbor." && around.kind == .text, "\(around.kind)")
        let secret = FakeNode("AXTextField", "hunter2", ["AXSubrole": "AXSecureTextField"])
        let web = FakeNode("AXTextField", "hunter2", ["AXDescription": "Your password"])
        let read = [secret, web].map { FieldReader.around($0) }
        check("a password field is never read",
            read.allSatisfy { $0.kind == .secure && $0.before == nil && $0.length == nil } && secret.textRead == 0 && web.textRead == 0, "\(read.map(\.kind))")
        let empty = FieldReader.around(FakeNode("AXTextArea", "Write a message", cursor: 0, ["AXPlaceholderValue": "Write a message"]))
        let mark = FieldReader.around(FakeNode("AXTextArea", "\u{FEFF}", cursor: 0))
        check("a placeholder is not text", empty.before == "" && empty.after == "" && mark.after == "", "\(empty)")
        check("a search field is one", FieldReader.kind(of: FakeNode("AXTextField", "", ["AXSubrole": "AXSearchField"])) == .search
            && FieldReader.kind(of: FakeNode("AXTextField", "", ["AXDescription": "Address and search bar"])) == .search
            && FieldReader.kind(of: FakeNode("AXTextField", "", ["AXTitle": "Research notes"])) == .text, "")
        check("a button takes no text, a list only in the Finder, and an unknown thing may",
            FieldReader.kind(of: FakeNode("AXButton")) == .notText && FieldReader.kind(of: FakeNode("AXOutline"), bundleID: "com.apple.finder") == .notText
                && FieldReader.kind(of: FakeNode("AXOutline"), bundleID: "com.example.sheets") == .unknown && FieldReader.kind(of: FakeNode("AXWebArea")) == .unknown, "")
        let silent = FakeNode("AXTextArea", text)
        silent.selected = nil
        check("a field that does not tell stays unknown", FieldReader.around(silent).before == nil && FieldReader.around(silent).kind == .text, "")
        let long = FakeNode("AXTextArea", String(repeating: "word ", count: 60_000), cursor: 150_000)
        long.textRead = 0
        let piece = FieldReader.around(long)
        check("a long text is read in pieces", piece.before?.count == FieldReader.window && long.textRead == 2, "\(long.textRead) questions")
        let smile = FieldReader.around(FakeNode("AXTextArea", String(repeating: "\u{1F600}", count: 900), cursor: 1_201), window: 1_000)
        check("no character is cut in half", smile.before?.contains("\u{FFFD}") == false && smile.after?.contains("\u{FFFD}") == false, "")

        // The whole reading, from an app to a context.
        let window = FakeNode("AXWindow", nil, ["AXTitle": "Greenhouse", "AXDocument": "file:///tmp/plan.md"], below: [
            FakeNode("AXStaticText", nil, ["AXValue": "Thandiwe approved the Quillon plan"]), field, secret,
            FakeNode("AXTextField", "Zorblax draft"), FakeNode("AXGroup", below: [FakeNode("AXStaticText", nil, ["AXValue": "Ask Oleksandr"])]),
        ])
        let app = FakeNode("AXApplication")
        app.nodes = ["AXFocusedWindow": window]
        func look(_ node: FieldNode?, names: Bool = true, seconds: Double = 5) -> DictationContext {
            let reading = ContextReading(DictationContext())
            ContextReader.look(app, field: node, bundleID: nil, names: names, until: Date().addingTimeInterval(seconds), reading)
            return reading.current
        }
        let found = look(field)
        check("names come from the window and not from other fields",
            found.names.map { names in ["Quillon", "Oleksandr"].allSatisfy(names.contains) && !names.contains { $0.contains("Zorblax") || $0.contains("hunter") } } ?? false
                && found.windowTitle == "Greenhouse" && found.document != nil, "\(found.names ?? [])")
        let hidden = look(secret)
        check("next to a password nothing is read", hidden == DictationContext(field: .secure), "")
        check("names only when they are wanted", look(field, names: false).names == nil, "")
        let late = look(field, seconds: -1)
        check("the field comes first when time is short", late.before == "We met " && late.names == nil && late.windowTitle == nil, "")
        var gone = found
        gone.forgetScreen()
        check("nothing of the screen is left after delivery",
            gone.before == nil && gone.after == nil && gone.selection == nil && gone.names == nil && gone.windowTitle == nil && gone.document == nil, "")
        let settings = AppSettings.shared
        check("password managers are never looked into",
            !ContextReader.mayRead("com.apple.Passwords", settings) && !ContextReader.mayRead("com.1password.1password", settings)
                && !ContextReader.mayRead("app.sotto.Sotto", settings) && ContextReader.mayRead("com.apple.mail", settings) && ContextReader.mayRead("com.apple.PasswordsLater", settings), "")
        settings[.neverReadApps].append("com.apple.mail")
        check("and neither is what the owner adds", !ContextReader.mayRead("com.apple.mail", settings), "")
        settings.reset(.neverReadApps)
        check("the self test looks at no app", ContextReader.start(settings).current.before == nil && ContextReader.start(settings).current.windowTitle == nil, "")
        check("practice has something to show", ContextReader.practice.names?.isEmpty == false && ContextReader.practice.field == .text, "")
    }

    // MARK: Learning

    private static func fixes(_ model: AppModel, _ check: SafetyTests.Check) async {
        let url = Paths.root.appendingPathComponent("fixes.sqlite")
        guard let store = try? Store(vault: model.vault, url: url) else { return check("a store for fixes", false, "") }
        let everyday = English.isEverydayWord
        func change(_ heard: String, _ wanted: String) -> Corrections.Change { .init(heard: heard, wanted: wanted) }
        store.saveTerms([VocabularyTerm(text: "Kedi"), VocabularyTerm(text: "Priya", kind: .person)])

        check("a fix toward a known word waits the first time", store.note([change("keti", "Kedi")], in: "one", isEveryday: everyday).isEmpty
            && store.waitingFixes.map(\.wanted) == ["Kedi"] && store.terms.first?.aliases == [], "")
        check("the same dictation does not count twice", store.note([change("keti", "Kedi")], in: "one", isEveryday: everyday).isEmpty && store.waitingFixes.first?.count == 1, "")
        check("and is learned from the second dictation", store.note([change("keti", "Kedi")], in: "two", isEveryday: everyday) == ["Kedi"]
            && store.terms.first?.aliases == ["keti"] && store.learnedFixes.count == 1, "")
        check("a new word waits for a yes", store.note([change("brindlo", "Brindlow")], isEveryday: everyday).isEmpty
            && store.waitingFixes.map(\.wanted) == ["Brindlow"] && !store.terms.contains { $0.text == "Brindlow" }, "")
        check("the same fix twice is learned", store.note([change("brindlo", "Brindlow")], isEveryday: everyday) == ["Brindlow"]
            && store.terms.contains { $0.text == "Brindlow" && $0.aliases == ["brindlo"] && $0.source == .corrections }, "")
        _ = store.note([change("cloud", "Claude")], isEveryday: everyday)
        _ = store.note([change("cloud", "Claude")], isEveryday: everyday)
        check("two ordinary words teach nothing", !store.terms.contains { $0.text == "Claude" } && store.waitingFixes.isEmpty, "")
        _ = store.note([change("quilt on", "Quilton")], in: "a", isEveryday: everyday)
        _ = store.note([change("quilt on", "Quilton")], in: "b", isEveryday: everyday)
        check("an ordinary word is never replaced from then on", store.terms.first { $0.text == "Quilton" }?.aliases == [], "")
        // A word that was right elsewhere: on screen, in the project, or in another dictation.
        _ = store.note([change("fjordli", "Fjordly")], in: "a", known: ["fjordli"], isEveryday: everyday)
        _ = store.note([change("fjordli", "Fjordly")], in: "b", known: ["fjordli"], isEveryday: everyday)
        check("a word that was on screen is not taken for a misheard one", store.waitingFixes.map(\.wanted) == ["Fjordly"] && !store.terms.contains { $0.text == "Fjordly" }, "")
        if let id = store.waitingFixes.first?.id { store.decline(id) }
        for id in ["c1", "c2", "c3", "c0"] {
            _ = try? store.beginRecording(id: id, targetApp: nil, audioFile: "none")
            store.update(id) {
                $0.rawText = "Run loomwrit get pods, please."
                $0.status = .done
            }
        }
        store.updateRun("c3") { $0.watched = true }
        _ = store.note([change("loomwrit", "Loomwright")], in: "c1", isEveryday: everyday)
        _ = store.note([change("loomwrit", "Loomwright")], in: "c2", isEveryday: everyday)
        check("nor is one that was left alone in another dictation", store.waitingFixes.map(\.wanted) == ["Loomwright"] && !store.terms.contains { $0.text == "Loomwright" }, "")
        store.delete("c3")
        _ = store.note([change("loomwrit", "Loomwright")], in: "c4", isEveryday: everyday)
        check("the dictations it was fixed in do not speak for it, and neither does one nobody could look at", store.terms.contains { $0.text == "Loomwright" }, "")
        _ = store.note([change("Priya", "Priyanka")], isEveryday: everyday)
        _ = store.note([change("Priya", "Priyanka")], isEveryday: everyday)
        check("somebody the owner knows is never renamed", !store.terms.contains { $0.aliases.contains("Priya") } && !store.terms.contains { $0.text == "Priyanka" }, "")
        store.waitingFixes.forEach { store.decline($0.id) }
        let before = store.fixes.count
        _ = store.note([change("7:30", "6:30"), change("https://a.example", "https://b.example"), change("robin@a.example", "robyn@a.example"), change("v12", "v13beta")], isEveryday: everyday)
        check("numbers and addresses teach nothing", store.fixes.count == before, "")

        if let id = store.learnedFixes.first(where: { $0.wanted == "Brindlow" })?.id { store.undo(id) }
        if let id = store.learnedFixes.first(where: { $0.wanted == "Kedi" })?.id { store.undo(id) }
        check("what was learned can be undone",
            !store.terms.contains { $0.text == "Brindlow" } && store.terms.first { $0.text == "Kedi" }?.aliases == [], "")
        check("and is not learned again", store.note([change("brindlo", "Brindlow")], isEveryday: everyday).isEmpty && store.note([change("keti", "Kedi")], isEveryday: everyday).isEmpty, "")
        _ = store.note([change("harbour lion", "Harborline"), change("seat book", "Seedbook")], isEveryday: everyday)
        for fix in store.waitingFixes { if fix.wanted == "Harborline" { store.accept(fix.id) } else { store.decline(fix.id) } }
        check("a yes adds the word, a no is remembered",
            store.waitingFixes.isEmpty && store.terms.contains { $0.text == "Harborline" } && !store.terms.contains { $0.text == "Seedbook" }
                && store.note([change("seat book", "Seedbook")], isEveryday: everyday).isEmpty && store.waitingFixes.isEmpty, "")
        let known = store.fixes.count
        try? store.reload()
        check("fixes outlast a restart", store.fixes.count == known && store.learnedFixes.contains { $0.wanted == "Harborline" }, "\(store.fixes.count) of \(known)")
        let bytes = ["", "-wal"].compactMap { try? Data(contentsOf: URL(fileURLWithPath: url.path + $0)) }
        check("and are sealed on disk", !bytes.isEmpty && !bytes.contains { $0.range(of: Data("Harborline".utf8)) != nil }, "")
        store.deleteAll()
        check("Delete Everything takes them too", store.fixes.isEmpty && (try? store.db.scalarInt("SELECT COUNT(*) FROM word_fix")) == 0, "")
    }

    private static func watching(_ check: SafetyTests.Check) {
        func outcome(_ pasted: String, _ looks: [String]) -> EditWatcher.Outcome {
            var fixes = EditWatcher.Fixes(pasted)
            looks.forEach { fixes.see($0) }
            return fixes.outcome
        }
        let pasted = "Tell keti the Quilon build is ready for the harbor."
        let one = outcome(pasted, ["Tell Kedi the Quilon build is ready for the harbor."])
        check("a corrected word is seen", one == .init(edited: true, wordsFixed: 1, changes: [.init(heard: "keti", wanted: "Kedi")], text: "Tell Kedi the Quilon build is ready for the harbor."), "\(one)")
        let two = outcome(pasted, ["Tell Ked the Quilon build is ready for the harbor.", "Tell Kedi the Quillon build is ready for the harbor."])
        check("a half typed word is replaced by the whole one", two.changes.map(\.wanted).sorted() == ["Kedi", "Quillon"], "\(two.changes)")
        let more = outcome(pasted, ["Tell Kedi the Quilon build is ready for the harbor.", "Tell Kedi the Quilon build is ready for the harbor. And bring the van, thanks a lot to all of you."])
        check("typing on after it is no edit", more.changes.map(\.wanted) == ["Kedi"] && more.wordsFixed == 1, "\(more)")
        let added = outcome(pasted, [pasted + " And bring the van."])
        check("neither is only typing on", !added.edited && added.changes.isEmpty, "\(added)")
        let reworded = outcome(pasted, ["Tell Kedi that everything is prepared, they may come by whenever they like."])
        check("a reworded text teaches nothing", reworded.changes.isEmpty && reworded.edited, "\(reworded)")
        let back = outcome(pasted, ["Tell Kedi the Quilon build is ready for the harbor.", pasted])
        check("a fix that was taken back teaches nothing", back.changes.isEmpty && !back.edited, "\(back)")
        check("a text that was taken out is undone", outcome(pasted, [""]).undone && outcome(pasted, [""]).changes.isEmpty, "")
        let grammar = outcome("I saw there house.", ["I saw their house."])
        check("grammar is no vocabulary", grammar.changes.isEmpty && grammar.edited, "\(grammar)")
        check("one word may be all there is", outcome("Keti", ["Kedi"]).changes == [.init(heard: "Keti", wanted: "Kedi")], "")
        var hasty = EditWatcher.Fixes(pasted)
        hasty.see("Tell Ked the Quilon build is ready for the harbor.")
        hasty.glance("Tell Kedi the Quilon build is ready for the harbor.")
        check("a word sent before it was seen twice teaches nothing wrong", hasty.outcome.changes.isEmpty, "\(hasty.outcome.changes)")
    }

    // MARK: Keys

    private static func keys(_ check: SafetyTests.Check) {
        func layout(_ id: String) -> Data? {
            let list = TISCreateInputSourceList([kTISPropertyInputSourceID: id] as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource]
            return list?.first.flatMap { TISGetInputSourceProperty($0, kTISPropertyUnicodeKeyLayoutData) }
                .map { Unmanaged<CFData>.fromOpaque($0).takeUnretainedValue() as Data }
        }
        let wanted: [(String, CGKeyCode)] = [
            ("US", 9), ("German", 9), ("French", 9), ("Dvorak", 47), ("DVORAK-QWERTYCMD", 9), ("Colemak", 9),
        ]
        let wrong = wanted.compactMap { name, key -> String? in
            guard let data = layout("com.apple.keylayout." + name) else { return "\(name) missing" }
            let found = Keys.keyCode(for: "v", layout: data)
            return found == key ? nil : "\(name): \(found.map { "\($0)" } ?? "none")"
        }
        check("V is found by the keyboard layout", wrong.isEmpty, "\(wrong)")
        check("the narrow grant of macOS 27.3 is told apart",
            Keys.access(isTrusted: true, isForAll: false) == .chosenApps && Keys.access(isTrusted: true, isForAll: true) == .full
                && Keys.access(isTrusted: true, isForAll: nil) == .full && Keys.access(isTrusted: false, isForAll: false) == .none, "")
        check("keys then go to the session", Keys.tap(for: .chosenApps) == .cgSessionEventTap && Keys.tap(for: .full) == .cghidEventTap, "")
        check("the self test presses no key", !Keys.send(.paste) && !Keys.send(.return), "")
    }

    private static func probe(_ check: SafetyTests.Check) {
        let field = FakeNode("AXTextArea", "Meet Thandiwe at Quillon", cursor: 5)
        let window = FakeNode("AXWindow", nil, ["AXTitle": "Secretplan"], below: [FakeNode("AXStaticText", nil, ["AXValue": "Ask Oleksandr"]), field])
        let app = FakeNode("AXApplication")
        app.nodes = ["AXFocusedWindow": window]
        let reading = ContextReading(DictationContext())
        ContextReader.look(app, field: field, bundleID: "com.example.app", names: true, until: Date().addingTimeInterval(5), reading)
        let report = ProbeCommand.report(reading.current, field: field, app: "com.example.app", milliseconds: 5)
        check("the probe prints lengths and never text",
            report.contains("5 characters") && report.contains("Names in the window") && !["Meet", "Thandiwe", "Quillon", "Secretplan", "Oleksandr"].contains(where: report.contains), report)
    }
}
