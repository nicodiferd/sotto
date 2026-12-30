import AppKit
import KeyboardShortcuts

/// What an edit by voice, a draft, a quick note and their shortcuts must never
/// do, found by three reviews. `--selftest --only edits`.
@MainActor
enum EditTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let settings = model.settings
        let saved = (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled)
        let features = Feature.pillFeatures.map { ($0, settings.isOn($0)) }
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = (false, false, false, false, false)
        defer {
            (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = saved
            features.forEach { settings.setOn($0.0, $0.1) }
            settings.reset(.editPreview)
            OutputService.outlet = OutputService.system
            LastPaste.now = nil
        }
        Feature.pillFeatures.forEach { settings.setOn($0, true) }
        await reading(check)
        instructions(check)
        answers(check)
        shortcuts(model, check)
        ownersKeys(model, check)
        await jobs(model, check)
        await recovery(model, check)
        await tooLong(model, check)
        await restoring(model, check)
        await changing(model, check)
        await sent(model, check)
        await over(model, check)
        await previewing(model, check)
    }

    /// The desk's dictations land in this text view, and what is selected there is read at key down.
    static func connect(_ desk: PillTests.Desk, _ app: LandingTests.App, _ bundleID: String = "com.example.editor") {
        OutputService.outlet.landing = app.outlet
        desk.controller.keysHeld = { false }
        desk.controller.contextSource = {
            let node = LandingTests.ViewNode(app.view)
            let around = FieldReader.around(node)
            var context = DictationContext(
                appName: "Notes", bundleID: bundleID, appKind: AppKind(bundleID: bundleID), processID: app.front, field: around.kind, before: around.before,
                after: around.after, selection: around.selection)
            if let start = around.start, let length = around.selected, length > 0 { context.selected = Selected(node: node, start: start, length: length) }
            context.place = FieldPlace(node: node, label: around.label)
            return ContextReader.read(context, app: nil, sources: [])
        }
    }

    private static func said(_ desk: PillTests.Desk, _ limit: Double = 6, _ done: (String) -> Bool = { _ in true }) async -> String {
        var last = ""
        await DictationTests.wait(limit) {
            switch desk.controller.phase {
            case .done(let text), .notice(let text): last = text
            default: return false
            }
            return done(last)
        }
        return last
    }

    private static func pause(_ seconds: Double) async { await DictationTests.pause(seconds) }

    // MARK: The selection

    private static func reading(_ check: SafetyTests.Check) async {
        let long = String(repeating: "Bring the poles. ", count: 860)
        let node = CursorTests.FakeNode("AXTextArea", long, cursor: 0, length: long.utf16.count)
        let around = FieldReader.around(node)
        check("a selection too long to read is never cut, and its length is known",
            around.selection == nil && around.selected == long.utf16.count && around.before == "", "\(around.selection?.count ?? -1) of \(around.selected ?? -1)")
        var context = DictationContext(field: .text)
        context.selected = Selected(node: node, start: 0, length: long.utf16.count)
        check("so an edit knows that it is too much", VoiceEdit.target(in: context) == .tooLong, "")
        let edges = VoiceEdit.edges(of: " First paragraph, a bit long.\n")
        check("white space around a selection is told apart from it", edges.lead == " " && edges.core == "First paragraph, a bit long." && edges.trail == "\n", "")
        check("a selection of white space is nothing", VoiceEdit.target(in: DictationContext(selection: " \n")) == .nothing, "")
    }

    // MARK: Is it an instruction

    private static func instructions(_ check: SafetyTests.Check) {
        for said in [
            "swap Priya and Anna", "change Tuesday to Monday and Priya to Anna", "say the bus leaves at ten", "remove the ferry leaves at seven",
            "please make it a list", "can you make this shorter", "Shorter.", "a bit more formal", "in Italian please", "as a list",
        ] { check("\"\(said)\" is an instruction", VoiceEdit.kind(of: said) == .instruction, "") }
        for said in [
            "The poles arrive on Friday, so nobody has to come.", "in the morning we leave for the harbor", "more people are coming on Friday",
            "the list is on the table", "Priya and Marek", "to be honest I would rather wait", "",
        ] { check("\"\(said)\" is a sentence to write", VoiceEdit.kind(of: said) == .replacement, "") }
        let missed = PillBench.cases.filter { !$0.name.hasSuffix("the better sentence") && VoiceEdit.kind(of: $0.said) != .instruction }.map(\.said)
        check("every instruction of the tuning set is taken as one", missed.isEmpty, "\(missed)")
    }

    // MARK: What the model may not write

    private static func answers(_ check: SafetyTests.Check) {
        let text = "Please ask Priyanka to send the 14 poles to Harborline by the 3rd."
        func refusal(_ output: String, _ said: String, _ original: String = text) -> VoiceEdit.Refusal? {
            if case .failure(let refusal) = VoiceEdit.check(output, job: .edit(original), said: said) { return refusal }
            return nil
        }
        let names = "Please ask Priya to send the 14 poles to Harborview by the 3rd."
        let numbers = "Kindly ask Priyanka to send the 40 poles to Harborline by the 8th."
        for said in ["fix the grammar", "make it formal", "change the wording"] { check("\"\(said)\" frees no name", refusal(names, said) == .names, "\(String(describing: refusal(names, said)))") }
        for said in ["update the wording", "make it less sentimental", "make it 2 sentences", "make it formal"] {
            check("\"\(said)\" frees no number", refusal(numbers, said) == .numbers, "\(String(describing: refusal(numbers, said)))")
        }
        check("a name that was said is free", refusal("Please ask Kedi to send the 14 poles to Harborline by the 3rd.", "change Priyanka to Kedi") == nil, "")
        check("and only that one", refusal("Please ask Kedi to send the 14 poles to Harborview by the 3rd.", "change Priyanka to Kedi") == .names, "")
        check("a number that was said is free", refusal(text.replacingOccurrences(of: "14", with: "15"), "make it 15 poles") == nil, "")
        check("and only that one", refusal(numbers, "make it 40 poles") == .numbers, "")
        check("a number may be written out", refusal("Please ask Priyanka to send the fourteen poles to Harborline by the 3rd.", "write the number in words") == nil, "")
        check("2.5 is not 25", refusal("We invested 25 million, sadly.", "make it formal", "we put in 2.5 million, sadly") == .numbers, "")
        check("words are numbers too", refusal("Bring nine chairs and forty poles, kindly.", "make it formal", "bring eight chairs and fourteen poles") == .numbers, "")
        check("will is not will not", refusal("We will not pay the invoice at present.", "make it formal", "we will pay the invoice now") == .negation, "")
        check("and the other way round", refusal("We will pay the invoice.", "shorter", "we will not pay the invoice before the roof is done") == .negation, "")
        check("unless that was asked for", refusal("We will not pay the invoice now.", "say that we will not pay", "we will pay the invoice now") == nil, "")
        check("a \"no\" at the start turns nothing", refusal("The roof is fine and we are ready.", "make it formal", "no, the roof is fine and we're ready to go") == nil, "")
        check("the instruction itself is no answer", refusal("Swap Priyanka and Anna.", "swap Priyanka and Anna") == .echo, "")
        check("nor is the text with the instruction in it", refusal("Make it a list. " + text, "make it a list") == .echo, "")
        let rude = "This damn heater is shit and I was late on Tuesday."
        check("one of two swear words may not go either", refusal("This heater is shit and I was late on Tuesday.", "fix the grammar", rude) == .swearing, "")
        check("\"informal\" is not \"formal\"", refusal("Heater broke, I was late Tuesday.", "make it informal", rude) == .swearing, "")
        check("the numbers of a list are not numbers of the text", refusal("1. Book the ferry\n2. Order poles", "make it a numbered list", "book the ferry and order poles") == nil, "")
        check("a translation keeps its digits", refusal("Chiedi a Priyanka di mandare 15 pali.", "translate to Italian", "Ask Priyanka to send 14 poles.") == .numbers
            && refusal("Chiedi a Priyanka di mandare 14 pali.", "translate to Italian", "Ask Priyanka to send 14 poles.") == nil, "")

        func draft(_ output: String, _ said: String) -> VoiceEdit.Refusal? {
            if case .failure(let refusal) = VoiceEdit.check(output, job: .draft, said: said) { return refusal }
            return nil
        }
        check("a draft holds what was said", draft("Hi Priya, I will be ten minutes late.", "tell priya i am 10 minutes late") == nil, "\(String(describing: draft("Hi Priya, I will be ten minutes late.", "tell priya i am 10 minutes late")))")
        check("no number of its own", draft("I will be there at 7:30.", "tell them i am late") == .numbers, "")
        check("no name of its own", draft("Hi Marek, I am late.", "tell them i am late") == .names, "")
        check("and no masked swearing", draft("The s**t printer is broken.", "tell them the shit printer is broken") == .swearing, "")
    }

    // MARK: Shortcuts

    private static func shortcuts(_ model: AppModel, _ check: SafetyTests.Check) {
        let saved = (PillHotkeys.take, PillHotkeys.release)
        defer { (PillHotkeys.take, PillHotkeys.release) = saved }
        var taken = Set<KeyboardShortcuts.Name>()
        PillHotkeys.take = { taken.insert($0) }
        PillHotkeys.release = { taken.remove($0) }
        PillHotkeys.apply(model.settings)
        check("shortcuts are taken while their features are on", taken == [.fixLast, .quickNote, .draft], "\(taken.count)")
        for feature in [Feature.quickNote, .editByVoice, .pillControls] { model.settings.setOn(feature, false) }
        PillHotkeys.apply(model.settings)
        check("and given back to other apps while they are off", taken.isEmpty, "\(taken.count)")
        for feature in [Feature.quickNote, .editByVoice, .pillControls] { model.settings.setOn(feature, true) }
    }

    /// The library as it is: what is stored by name, and what is registered by its keys.
    private final class Keyboard {
        var stored: [KeyboardShortcuts.Name: KeyboardShortcuts.Shortcut] = [:]
        var registered = Set<KeyboardShortcuts.Shortcut>()

        var keys: ShortcutKeys.Keyboard {
            .init(
                get: { self.stored[$0] },
                set: { self.stored[$0] = $1 },
                clear: { name in if let keys = self.stored.removeValue(forKey: name) { self.registered.remove(keys) } },
                take: { name in if let keys = self.stored[name] { self.registered.insert(keys) } },
                release: { name in if let keys = self.stored[name] { self.registered.remove(keys) } })
        }
        func works(_ name: KeyboardShortcuts.Name) -> Bool { stored[name].map(registered.contains) ?? false }
    }

    /// Whatever the owner set in 0.3.0 works at the first launch of 4.0.
    private static func ownersKeys(_ model: AppModel, _ check: SafetyTests.Check) {
        let settings = model.settings
        let saved = (PillHotkeys.take, PillHotkeys.release, ShortcutKeys.keyboard)
        defer {
            (PillHotkeys.take, PillHotkeys.release, ShortcutKeys.keyboard) = saved
            settings.reset(.emptiedShortcuts)
        }
        let added = ShortcutKeys.added.map(\.name)
        for own in [KeyboardShortcuts.Name.dictate, .pasteLast] {
            for new in added {
                guard let keys = new.defaultShortcut else { continue }
                let keyboard = Keyboard()
                for name in [.dictate, .pasteLast] + added { keyboard.stored[name] = name.defaultShortcut }
                keyboard.stored[own] = keys
                ShortcutKeys.keyboard = keyboard.keys
                PillHotkeys.take = { keyboard.keys.take($0) }
                settings.reset(.emptiedShortcuts)
                ShortcutKeys.settle(settings)
                var works = keyboard.works(.dictate) && keyboard.works(.pasteLast)
                // Every switch off and on again, and what Hotkeys lets go of.
                for isOn in [false, true, false] {
                    for feature in [Feature.quickNote, .editByVoice, .pillControls] { settings.setOn(feature, isOn) }
                    PillHotkeys.apply(settings)
                    for name in [KeyboardShortcuts.Name.swapLast, .finishAndSend, .teach] { isOn ? keyboard.keys.take(name) : ShortcutKeys.release(name) }
                    works = works && keyboard.works(.dictate) && keyboard.works(.pasteLast)
                }
                let note = ShortcutKeys.note(new, settings)
                check("\(own.rawValue) on the keys of \(new.rawValue) keeps working, and the new one is empty and says why",
                    works && keyboard.stored[own] == keys && keyboard.stored[new] == nil && note?.contains(keys.description) == true
                        && added.filter { $0 != new }.allSatisfy { keyboard.stored[$0] != nil && ShortcutKeys.note($0, settings) == nil }, note ?? "no note")
            }
        }

        // With the keys 0.3.0 came with, nothing is emptied.
        let keyboard = Keyboard()
        for name in [.dictate, .pasteLast] + added { keyboard.stored[name] = name.defaultShortcut }
        ShortcutKeys.keyboard = keyboard.keys
        settings.reset(.emptiedShortcuts)
        ShortcutKeys.settle(settings)
        check("with the usual keys every new shortcut has its own", keyboard.stored.count == 2 + added.count && settings[.emptiedShortcuts].isEmpty, "")

        // Recorded later, in Settings.
        keyboard.stored[.draft] = keyboard.stored[.dictate]
        ShortcutKeys.settle(settings)
        check("a new shortcut recorded on the owner's keys is emptied", keyboard.stored[.draft] == nil && keyboard.works(.dictate) && ShortcutKeys.note(.draft, settings) != nil, "")
        keyboard.stored[.dictate] = .init(.f5)
        ShortcutKeys.settle(settings)
        check("the reason goes when it is no longer true", ShortcutKeys.note(.draft, settings) == nil && keyboard.works(.dictate), "")
        keyboard.stored[.quickNote] = keyboard.stored[.fixLast]
        ShortcutKeys.keyboard.take(.fixLast)
        ShortcutKeys.release(.quickNote)
        check("letting go of one never takes the keys of another", keyboard.works(.fixLast), "")
        for feature in [Feature.quickNote, .editByVoice, .pillControls] { settings.setOn(feature, true) }
    }

    // MARK: What a recording is for

    private static func hold(_ desk: PillTests.Desk, _ job: PillJob) async {
        desk.controller.startHeld(for: job)
        desk.mic.emit(0.6)
        await pause(0.4)
    }

    private static func jobs(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? PillTests.Desk(model) else { return check("a pill desk", false, "") }
        desk.controller.contextSource = { ContextReader.read(DictationContext(appName: "Chat"), app: nil, sources: []) }
        desk.controller.editModel = { _, _, _, _ in "I will be late." }

        desk.hears("the pergola needs paint")
        await hold(desk, .note)
        desk.controller.cancel()
        check("letting go of the note key after a cancel is no tap", desk.controller.finishHeld(), "")
        desk.controller.undoCancel()
        await desk.settle()
        check("a cancelled note comes back as a note", desk.pasted.isEmpty && desk.store.quickNotes().map(\.text) == ["the pergola needs paint"], "\(desk.pasted)")

        desk.hears("tell them i am late")
        await hold(desk, .draft)
        desk.controller.cancel()
        desk.controller.finishHeld()
        desk.controller.undoCancel()
        await desk.settle()
        check("a cancelled draft comes back as a draft", desk.pasted == ["I will be late."], "\(desk.pasted)")
        let draft = desk.store.items.first
        if let draft {
            check("what it was for is saved with it", desk.store.runs[draft.id]?.job == "draft", "")
            desk.models.polish = .ready
            desk.controller.repolish(draft.id)
            await desk.settle()
            desk.controller.retranscribe(draft.id)
            await desk.settle()
            check("Clean Up Again and Transcribe Again leave a draft alone",
                !desk.controller.canRedo(draft) && desk.store.item(draft.id)?.cleanText == "I will be late.", desk.store.item(draft.id)?.deliveredText ?? "none")
            let other = await desk.controller.cleanAnother(draft.id, style: .rewrite)
            check("and there is no other version of it", (try? other.get()) == nil, "")
            desk.models.polish = .notDownloaded
        }

        // Heard as nothing at first.
        desk.pasted = []
        desk.hears("")
        await hold(desk, .note)
        desk.controller.finishHeld()
        await desk.settle()
        desk.hears("order more screws")
        desk.controller.tryAgain()
        await desk.settle()
        check("Try Again on a note makes a note", desk.pasted.isEmpty && desk.store.quickNotes().contains { $0.text == "order more screws" }, "\(desk.pasted)")

        // A tap on the note key while something else is recorded.
        desk.hears("hands free and still going")
        desk.controller.toggle()
        desk.mic.emit(0.6)
        await pause(0.4)
        desk.controller.startHeld(for: .note)
        check("a tap on the note key does not end a hands-free dictation", !desk.controller.finishHeld() && desk.controller.isRecording, "")
        desk.controller.toggle()
        await desk.settle()
        check("which is pasted as always", desk.pasted == ["hands free and still going"], "\(desk.pasted)")
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func recovery(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? PillTests.Desk(model) else { return check("a pill desk", false, "") }
        desk.controller.editModel = { _, _, _, _ in "I will be late." }
        for (id, job, raw) in [("note", PillJob.note, "buy tape"), ("draft", .draft, "tell them i am late"), ("edit", .edit, "make it a list")] {
            _ = try? desk.store.beginRecording(id: id, targetApp: "Chat", audioFile: id + ".sjournal")
            desk.store.updateRun(id) { $0.job = job.rawValue }
            desk.store.update(id) {
                $0.rawText = raw
                $0.status = .cleaning
            }
        }
        await desk.controller.recoverUnfinished()
        check("a note cut short by a crash is a note", desk.store.quickNotes().map(\.text) == ["buy tape"], "\(desk.store.quickNotes().count)")
        check("a draft is written", desk.store.item("draft")?.cleanText == "I will be late.", desk.store.item("draft")?.deliveredText ?? "none")
        check("an edit keeps what was said, and nothing is pasted", desk.store.item("edit")?.deliveredText == "make it a list" && desk.pasted.isEmpty, "\(desk.pasted)")
        try? FileManager.default.removeItem(at: desk.file)
    }

    // MARK: Too much

    private static func tooLong(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? PillTests.Desk(model) else { return check("a pill desk", false, "") }
        desk.controller.contextSource = {
            var context = DictationContext(appName: "Notes", field: .text)
            context.selected = Selected(node: nil, start: 0, length: 14_500)
            return ContextReader.read(context, app: nil, sources: [])
        }
        var asked = 0
        desk.controller.editModel = { _, _, _, _ in
            asked += 1
            return "anything"
        }
        desk.hears("fix the typos")
        desk.controller.hotkeyDown()
        desk.mic.emit(0.6)
        await pause(0.45)
        check("the pill says that too much is selected", desk.face.note == PillWords.tooMuchSelected, desk.face.note ?? "none")
        desk.controller.hotkeyUp()
        await desk.settle()
        let item = desk.store.items.first
        check("an edit of too much is refused, not cut", desk.pasted.isEmpty && asked == 0 && item?.rawText == "fix the typos" && desk.store.runs[item?.id ?? ""]?.cleanup == "edit.tooLong", "\(desk.pasted)")
        check("and the pill says why", desk.controller.phase == .notice(PillWords.tooMuchSelected), "\(desk.controller.phase)")
        try? FileManager.default.removeItem(at: desk.file)
    }

    // MARK: Quick notes

    private static func restoring(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? PillTests.Desk(model) else { return check("a pill desk", false, "") }
        let store = desk.store
        func note(_ id: String, _ text: String, _ age: Double) { store.saveQuickNote(.init(id: id, createdAt: Date() - age, updatedAt: Date() - age, text: text)) }
        note("roof", "The roof needs 14 screws", 60)
        note("open", "Ferry at seven", 30)
        let backup = Paths.root.appendingPathComponent("edit-notes-\(UUID().uuidString).sqlite")
        try? store.snapshot(to: backup)
        defer { [backup, desk.file].forEach { try? FileManager.default.removeItem(at: $0) } }

        let book = QuickNoteBook(store: store)
        var saves = 0
        book.onSaved = { saves += 1 }
        check("opening and closing the window writes nothing", { book.flush(); return saves == 0 }(), "")
        book.text = "spoiled"
        book.flush()
        check("typing asks for a backup", saves == 1, "\(saves)")
        if let roof = book.notes.first(where: { $0.id == "roof" }) { book.delete(roof) }
        check("a deleted note can be taken back for a moment", book.deleted?.id == "roof" && !store.quickNotes().contains { $0.id == "roof" }, "")
        book.undoDelete()
        check("and is there again", store.quickNotes().contains { $0.id == "roof" } && book.deleted == nil, "")
        if let roof = book.notes.first(where: { $0.id == "roof" }) { book.delete(roof) }
        if let open = book.notes.first { book.open(open) }

        try? store.restore(from: backup)
        check("after a restore the open window shows the restored notes", Set(book.notes.map(\.text)) == ["The roof needs 14 screws", "Ferry at seven"] && book.text == "Ferry at seven", "\(book.notes.map(\.text)) \(book.text)")
        book.flush()
        check("and closing it leaves them as they are", store.quickNotes().contains { $0.id == "open" && $0.text == "Ferry at seven" }, "")

        // Typed and not saved yet when the restore comes.
        book.text = "Ferry at eight"
        book.flush()
        book.text = "Ferry at nine, tell Marek"
        try? store.restore(from: backup)
        book.flush()
        check("what was being typed is kept next to the restored note",
            Set(store.quickNotes().map(\.text)) == ["The roof needs 14 screws", "Ferry at seven", "Ferry at nine, tell Marek"], "\(store.quickNotes().map(\.text))")

        // Sealed with a key this Mac does not have.
        try? store.db.run("UPDATE quick_note SET text_enc = ? WHERE id = 'roof'", [.blob(Data(repeating: 7, count: 64))])
        try? store.reload()
        let other = QuickNoteBook(store: store)
        other.notes.forEach { other.open($0) }
        other.flush()
        let left = (try? store.db.query("SELECT id FROM quick_note WHERE id = 'roof'") { $0.text(0) })?.count ?? 0
        check("a note that cannot be opened is not shown as empty, and stays on disk", !other.notes.contains { $0.id == "roof" } && left == 1, "\(left)")

        if let first = other.notes.first { other.delete(first) }
        store.deleteAll()
        other.undoDelete()
        check("Delete Everything cannot be taken back by the note window", store.quickNotes().isEmpty, "")
    }

    // MARK: Changing a pasted text

    private static func changing(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? PillTests.Desk(model) else { return check("a pill desk", false, "") }
        let app = LandingTests.App("I was late")
        connect(desk, app)
        desk.hears("Because of the rain.")
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait { app.view.string.hasSuffix("rain.") }
        check("a dictation is fitted behind what is there", app.view.string == "I was late because of the rain.", app.view.string)
        check("Undo is offered where the text can be found", desk.face.actions.contains(.undoPaste), "\(desk.face.actions)")
        await pause(0.5)
        // The owner goes on typing, and then fixes a word.
        app.view.insertText(" Sorry about that.", replacementRange: NSRange(location: NSNotFound, length: 0))
        let id = desk.store.items.first?.id ?? ""
        desk.controller.saveEdit(id, text: "Because of the heavy rain.")
        var message = await desk.controller.putFixed("Because of the heavy rain.", for: id)
        await DictationTests.wait { app.view.string.contains("heavy") }
        check("Fix Last changes the pasted text where it is, fitted again, and leaves what was typed since",
            app.view.string == "I was late because of the heavy rain. Sorry about that." && message == "Pasted the fix", "\(app.view.string) \(message)")
        check("without a key that undoes", app.pressed.allSatisfy { $0 == .paste }, "\(app.pressed)")
        await pause(0.5)
        app.type("strong", over: "heavy")
        message = await desk.controller.putFixed("Because of the light rain.", for: id)
        check("a text that was changed since is left alone, and the fix is copied",
            app.view.string == "I was late because of the strong rain. Sorry about that." && message == "Copied the fix. Press \u{2318}V"
                && app.clipboard.string(forType: .string)?.lowercased() == "because of the light rain.", "\(app.view.string) \(message)")
        desk.controller.undoPaste()
        let undo = await said(desk) { $0.contains("Undo") }
        check("and Undo takes nothing out of it", app.view.string == "I was late because of the strong rain. Sorry about that." && undo == "Undo it in the app", undo)
        await DictationTests.wait(5) { desk.controller.phase == .idle }

        // Undo takes out the dictation and not what was typed after it.
        app.set("Hello.")
        desk.hears("The roof is done.")
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait { app.view.string == "Hello. The roof is done." }
        app.view.insertText(" Bye.", replacementRange: NSRange(location: NSNotFound, length: 0))
        desk.controller.undoPaste()
        await DictationTests.wait { app.view.string == "Hello. Bye." }
        check("Undo takes out exactly the dictation", app.view.string == "Hello. Bye.", app.view.string)
        await pause(0.2)
        check("which is noted, and nothing is learned", desk.store.runs[desk.store.items.first?.id ?? ""]?.undone == true, "")
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func sent(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? PillTests.Desk(model) else { return check("a pill desk", false, "") }
        let app = LandingTests.App()
        connect(desk, app)
        desk.hears("the roof is done")
        desk.controller.chain.steps[.cleanup] = { draft, _ in
            var draft = draft
            draft.cleaned = "The roof is done."
            return draft
        }
        desk.controller.hotkeyDown()
        desk.mic.emit(0.6)
        await pause(0.4)
        desk.controller.finishAndSend()
        desk.controller.hotkeyUp()
        await desk.settle()
        let actions = desk.face.actions
        check("after Finish and Send there is nothing to undo or to swap",
            app.pressed == [.paste, .return] && !actions.contains(.undoPaste) && !actions.contains(.whatISaid), "\(app.pressed) \(actions)")
        let before = app.view.string
        _ = await desk.controller.putFixed("The roof is open.", for: desk.store.items.first?.id ?? "")
        check("and a fix does not go into the next message", app.view.string == before, app.view.string)

        // A terminal shows its output, not the line being typed.
        connect(desk, app, "com.apple.Terminal")
        await DictationTests.wait(4) { desk.controller.phase == .idle }
        await desk.dictate()
        await desk.settle()
        check("in a terminal Undo is not offered", !desk.face.actions.contains(.undoPaste), "\(desk.face.actions)")
        try? FileManager.default.removeItem(at: desk.file)
    }

    // MARK: Over the selection

    private static func over(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? PillTests.Desk(model) else { return check("a pill desk", false, "") }
        model.settings[.editPreview] = false
        let app = LandingTests.App()
        connect(desk, app)
        var answer = "First paragraph, short."
        var meanwhile: () -> Void = {}
        desk.controller.editModel = { _, _, _, _ in
            await MainActor.run { meanwhile() }
            return answer
        }
        let page = "Title\nFirst paragraph, a bit long, honestly.\nSecond paragraph."
        app.set(page)
        app.select("First paragraph, a bit long, honestly.\n", in: page)
        desk.hears("make it shorter")
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait { app.view.string.contains("short.") }
        check("a paragraph selected with its line break keeps it", app.view.string == "Title\nFirst paragraph, short.\nSecond paragraph.", app.view.string)
        check("after an edit there is Undo, and no What I said", desk.face.actions == [.undoPaste, .fix], "\(desk.face.actions)")
        await pause(0.4)
        desk.controller.undoPaste()
        await DictationTests.wait { app.view.string == page }
        check("Undo brings the replaced text back", app.view.string == page, app.view.string)
        await DictationTests.wait(4) { desk.controller.phase == .idle }

        // Another place is selected by the time the model is done.
        app.select("First paragraph, a bit long, honestly.", in: page)
        meanwhile = { app.select("Second paragraph.", in: page) }
        await desk.dictate()
        await desk.settle()
        check("an edit goes over nothing but what it was given", app.view.string == page, app.view.string)
        check("it is on the clipboard then", app.clipboard.string(forType: .string) == answer, app.clipboard.string(forType: .string) ?? "none")
        let notice = await said(desk)
        check("and the pill says so", notice == Landing.changed.message, notice)
        await DictationTests.wait(4) { desk.controller.phase == .idle }

        // The same words, selected in another place.
        let twice = "Call Dana today. Call Dana today."
        app.set(twice)
        app.view.setSelectedRange(NSRange(location: 0, length: 16))
        meanwhile = { app.view.setSelectedRange(NSRange(location: 17, length: 16)) }
        answer = "Dana, today."
        await desk.dictate()
        await desk.settle()
        check("not even over the same words somewhere else", app.view.string == twice, app.view.string)
        await DictationTests.wait(4) { desk.controller.phase == .idle }
        meanwhile = {}

        // 14,500 characters: nothing of it may go.
        let long = String(repeating: "Bring the poles to the harbour. ", count: 450)
        app.select(long)
        desk.hears("fix the typos")
        await desk.dictate()
        await desk.settle()
        check("a long letter is not replaced by its edited beginning", app.view.string == long, "\(app.view.string.count) of \(long.count)")
        await DictationTests.wait(4) { desk.controller.phase == .idle }

        // The old text cannot be kept.
        app.select(page)
        answer = "A shorter page."
        desk.hears("make it shorter")
        try? desk.store.db.exec("CREATE TRIGGER no_edit BEFORE INSERT ON dictation_edit BEGIN SELECT RAISE(ABORT, 'full'); END;")
        await desk.dictate()
        await desk.settle()
        check("a text that cannot be kept is not replaced", app.view.string == page, app.view.string)
        try? desk.store.db.exec("DROP TRIGGER no_edit;")
        await DictationTests.wait(4) { desk.controller.phase == .idle }

        // A draft over a selection.
        app.select("tell them something", in: "Hi. tell them something Bye.")
        desk.hears("tell them i am late")
        answer = "I am running late."
        await hold(desk, .draft)
        desk.controller.finishHeld()
        await desk.settle()
        await DictationTests.wait { app.view.string.contains("running") }
        check("a draft over a selection keeps the text it replaced",
            app.view.string == "Hi. I am running late. Bye." && desk.store.items.first?.replacedText == "tell them something", app.view.string)
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func previewing(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? PillTests.Desk(model) else { return check("a pill desk", false, "") }
        model.settings[.editPreview] = true
        let app = LandingTests.App()
        connect(desk, app)
        desk.controller.editModel = { _, _, _, _ in "Ferry at seven." }
        var offer: VoiceEditOffer?
        desk.controller.onEditPreview = { offer = $0 }
        let text = "The ferry leaves the old harbor at seven."
        app.select(text)
        desk.hears("shorter")
        await desk.dictate()
        await desk.settle()
        guard let offer else { return check("an edit is shown first", false, "") }
        let item = desk.store.item(offer.id)
        check("what is shown is saved already, with the text it will replace", item?.cleanText == "Ferry at seven." && item?.replacedText == text && item?.rawText == "shorter", "")
        app.front = 200
        desk.controller.acceptEdit(offer)
        await desk.settle()
        check("Accept with another app in front pastes nothing there", app.view.string == text && app.pressed.isEmpty, app.view.string)
        await DictationTests.wait(4) { desk.controller.phase == .idle }
        app.front = 100
        app.view.setSelectedRange(NSRange(location: 3, length: 0))
        desk.controller.acceptEdit(offer)
        await desk.settle()
        check("nor when the selection is gone", app.view.string == text && app.pressed.isEmpty, app.view.string)
        await DictationTests.wait(4) { desk.controller.phase == .idle }
        app.select(text)
        desk.controller.acceptEdit(offer)
        await desk.settle()
        await DictationTests.wait { app.view.string == "Ferry at seven." }
        check("with the selection still there it is replaced", app.view.string == "Ferry at seven." && desk.store.item(offer.id)?.pasted == true, app.view.string)
        check("and Fix Last and Undo are about this edit", desk.controller.lastDelivered?.id == offer.id && desk.face.actions == [.undoPaste, .fix], "\(desk.face.actions)")
        try? FileManager.default.removeItem(at: desk.file)
    }
}

extension LandingTests.App {
    /// Shows a text and selects all of it, or a part.
    func select(_ part: String, in text: String? = nil) {
        let text = text ?? part
        // Selecting takes a click, which the self test does not count.
        OwnPaste.forget()
        if view.string != text { view.string = text }
        view.setSelectedRange((text as NSString).range(of: part))
    }
}
