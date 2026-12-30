import AppKit
import Foundation
import KeyboardShortcuts
import SwiftUI

/// `--selftest --only words`: words that go to another Mac in one locked file.
/// Everything in here is made up.
@MainActor
enum WordsTests {
    static let passphrase = "seven slow green boats"

    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let (store, settings) = (model.store, model.settings)
        let keyboard = (ShortcutKeys.keyboard, settings.learnOwnVoice, settings.backupsEnabled)
        (settings.learnOwnVoice, settings.backupsEnabled) = (false, false)
        var keys: [KeyboardShortcuts.Name: KeyboardShortcuts.Shortcut] = [:]
        let names = (ShortcutKeys.first + ShortcutKeys.added).map(\.name)
        func usualKeys() { for name in names { keys[name] = name.defaultShortcut } }
        ShortcutKeys.keyboard = .init(get: { keys[$0] }, set: { keys[$0] = $1 }, clear: { keys[$0] = nil }, take: { _ in }, release: { _ in })
        func empty() {
            store.deleteAll()
            for setting in CarriedSetting.all { setting.clear(settings) }
            settings.reset(.appChoices)
            settings.reset(.emptiedShortcuts)
            usualKeys()
        }
        empty()
        defer {
            empty()
            (ShortcutKeys.keyboard, settings.learnOwnVoice, settings.backupsEnabled) = keyboard
        }

        // The first Mac, with something private in every corner.
        fill(store, settings)
        let odd = KeyboardShortcuts.Shortcut(.j, modifiers: [.control, .option, .command]), other = KeyboardShortcuts.Shortcut(.k, modifiers: [.control, .option, .command])
        (keys[.dictate], keys[.pasteLast], keys[.teach]) = (odd, other, nil)
        let file = WordsMove.pack(store, settings)
        let plain = String(decoding: (try? JSONEncoder().encode(file)) ?? Data(), as: UTF8.self)
        let private_ = ["cellar", "lighthouse", "wrote by mail", "Wojtek", "lives upstairs", "quick thought", "0.4242", "Tamsin", "plants tomatoes"]
        check("the file has the words and nothing else", plain.contains("Quillon") && !private_.contains(where: plain.contains), private_.filter(plain.contains).joined(separator: ", "))
        check("what goes along is counted in plain words",
            WordsMove.summary(file) == "4 words and names, 3 misheard spellings, 1 snippet, 2 styles for apps, 3 settings, and 3 shortcuts", WordsMove.summary(file))

        // The lock.
        guard let locked = try? file.locked(with: passphrase, rounds: 1_000) else { return check("the file is locked", false, "") }
        check("nothing can be read in the locked file", !String(decoding: locked, as: UTF8.self).contains("Quillon") && locked.range(of: Data("Quillon".utf8)) == nil, "")
        check("the passphrase opens it", (try? WordsFile.unlocked(locked, with: passphrase)) == file, "")
        func refusal(_ data: Data, _ typed: String) -> WordsFileError? {
            do { _ = try WordsFile.unlocked(data, with: typed); return nil } catch { return error as? WordsFileError }
        }
        check("another passphrase does not", refusal(locked, "seven slow green boat") == .wrongPassphrase, "")
        check("a file that is something else says so", refusal(Data("{}".utf8), passphrase) == .notOurs && refusal(Data(count: 40), passphrase) == .notOurs, "")
        var bent = (try? JSONSerialization.jsonObject(with: locked)) as? [String: Any] ?? [:]
        bent["rounds"] = 999
        check("nothing around the lock can be changed", refusal((try? JSONSerialization.data(withJSONObject: bent)) ?? Data(), passphrase) == .wrongPassphrase, "")
        bent["rounds"] = 2_000_000_000
        check("a file cannot keep Sotto busy for hours", refusal((try? JSONSerialization.data(withJSONObject: bent)) ?? Data(), passphrase) == .notOurs, "")
        bent["sottoWords"] = 2
        check("a newer file asks for a newer Sotto", refusal((try? JSONSerialization.data(withJSONObject: bent)) ?? Data(), passphrase) == .newer, "")
        check("a short passphrase is refused", (try? file.locked(with: "boats", rounds: 1)) == nil, "")
        let composed = "caf\u{00E9} by the river", taken = "cafe\u{0301} by the river"
        check("an accent typed another way is the same passphrase", (try? WordsFile.unlocked(try file.locked(with: composed, rounds: 1), with: taken)) == file, "")

        // A new Mac.
        empty()
        let first = WordsMove.bringIn(file, store, settings)
        let quillon = store.terms.first { $0.text == "Quillon" }
        check("a new Mac has all of it",
            Set(store.terms.map(\.text)) == ["Quillon", "Ilse Brandt", "Harborline", "Brindlow"] && quillon?.aliases == ["quill on", "killon"] && quillon?.isPinned == true
                && store.terms.first { $0.text == "Ilse Brandt" }?.kind == .person && store.terms.first { $0.text == "Brindlow" }?.enabled == false, "\(store.terms.map(\.text))")
        check("the snippets, styles and switches too",
            store.personal.snippets.map(\.phrase) == ["my garden address"] && settings[.appChoices].groups["mail"]?.cleanup == .rewrite
                && settings[.appChoices].apps["com.example.pad"]?.cleanup == .off && !settings.playSounds && settings[.pillPlace] == .top && !settings.isOn(.catchUp), "")
        check("and the shortcuts, also one without keys", keys[.dictate] == odd && keys[.pasteLast] == other && keys[.teach] == nil && keys[.fixLast] == KeyboardShortcuts.Name.fixLast.defaultShortcut, "")
        check("a word that is used a lot is still listened for first", (store.personal.uses[quillon?.id ?? ""]?.weight ?? 0) > 2, "")
        check("no voice and no remark came along", store.terms.allSatisfy { !$0.knowsVoice && $0.note.isEmpty }, "")
        check("Sotto says what it added", first.summary == WordsMove.summary(file).replacingOccurrences(of: ", 3 misheard spellings", with: ""), first.summary)
        let second = WordsMove.bringIn(file, store, settings)
        check("the same file again adds nothing, and the way back stays", second.isEmpty && store.terms.count == 4 && store.personal.brought == first, second.summary)

        // W40: the row in Settings asks first. Its dialog is not opened here: it could come to the front.
        let rows = SelfTest.stage(AnyView(DashboardWindow.shared.environment(Form { WordsRows() }.formStyle(.grouped))), size: NSSize(width: 560, height: 320))
        // A window describes itself only once it was asked the way VoiceOver does.
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        var asked: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier), kAXWindowsAttribute as CFString, &asked)
        _ = PracticeDriver.spoken(in: rows)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let spoken = PracticeDriver.spoken(in: rows)
        rows.orderOut(nil)
        check("Take Back in Settings asks first, and says what goes", spoken.contains("Take Back\u{2026}") && first.question.contains(first.summary) && first.question.contains("What you changed since stays"), spoken)

        // It is still known after a restart.
        try? store.reload()
        check("it can be taken back after a restart", store.personal.brought == first, "")
        if var mine = store.terms.first(where: { $0.text == "Harborline" }) {
            mine.note = "the ferry"
            store.saveTerms([mine])
        }
        settings[.pillPlace] = .cursor
        WordsMove.takeBack(store, settings)
        check("taken back, what the owner changed since stays",
            store.terms.map(\.text) == ["Harborline"] && store.personal.snippets.isEmpty && settings[.appChoices] == AppChoices() && settings.playSounds
                && settings.isOn(.catchUp) && settings[.pillPlace] == .cursor && store.personal.brought == nil, "\(store.terms.map(\.text))")
        check("the shortcuts are as before", names.allSatisfy { keys[$0] == $0.defaultShortcut }, "")
        check("and it can be brought in again", WordsMove.bringIn(file, store, settings).words.count == 3, "")

        // A Mac that is in use.
        empty()
        let own = VocabularyTerm(text: "quillon", aliases: ["killon"], kind: .company)
        store.saveTerms([own, VocabularyTerm(text: "Harbor Lane", aliases: ["harborline"]), VocabularyTerm(text: "quill on")])
        store.personal.save(Snippet(phrase: "My garden address", text: "here"))
        store.personal.refuse("ilsa brand", for: "Ilse Brandt")
        settings.playSounds = false
        settings.playSounds = true
        settings[.appChoices] = AppChoices(groups: ["mail": AppProfile(cleanup: .tidy)])
        keys[.fixLast] = odd
        let into = WordsMove.bringIn(file, store, settings)
        let kept = store.terms.first { $0.id == own.id }
        check("what is here stays: the spelling, the kind, the snippet, the style",
            kept?.text == "quillon" && kept?.kind == .company && store.personal.snippets.map(\.text) == ["here"] && settings[.appChoices].groups["mail"]?.cleanup == .tidy, "")
        check("a misheard spelling that is a word here is not added", kept?.aliases == ["killon"] && into.misheard.isEmpty, "\(kept?.aliases ?? [])")
        check("nor a word that is a misheard spelling here", !store.terms.contains { $0.text == "Harborline" }, "")
        check("nor a spelling the owner said no to", store.terms.first { $0.text == "Ilse Brandt" }?.aliases == [], "")
        check("a switch that was used here stays, also at what it was at first", settings.playSounds && into.settings["playSounds"] == nil, "")
        check("keys another shortcut has here are not taken", keys[.dictate] == KeyboardShortcuts.Name.dictate.defaultShortcut && keys[.fixLast] == odd && keys[.pasteLast] == other, "")
        let all = names.compactMap { keys[$0] }
        check("no two shortcuts have the same keys", Set(all).count == all.count, "")
        WordsMove.takeBack(store, settings)
        check("taking back leaves what was here", store.terms.count == 3 && store.personal.snippets.count == 1 && settings[.appChoices].groups["mail"]?.cleanup == .tidy && settings[.appChoices].apps.isEmpty, "\(store.terms.map(\.text))")

        // An entry here learns a spelling, and forgets it again.
        empty()
        store.saveTerms([VocabularyTerm(text: "Quillon", aliases: ["quilon"])])
        WordsMove.bringIn(file, store, settings)
        let learned = store.terms.first?.aliases
        WordsMove.takeBack(store, settings)
        check("new misheard spellings are added to an entry, and only they go again", learned == ["quilon", "quill on", "killon"] && store.terms.first?.aliases == ["quilon"], "\(learned ?? [])")
        // W46: how much each word is used is written once, not once per word.
        empty()
        let many = WordsFile(words: (0..<120).map { .init(text: "Quillon\($0)", weight: 2) })
        func written() -> Int { (try? store.db.query("SELECT total_changes()") { $0.int(0) })?.first.map { Int($0) } ?? 0 }
        let before = written()
        WordsMove.bringIn(many, store, settings)
        check("a large Directory is brought in without writing all counts for each word", store.personal.uses.count == 120 && written() - before < 130, "\(written() - before) rows for 120 words")
        store.deleteAll()
        check("Delete Everything takes the way back too", store.personal.brought == nil, "")
        check("the sentence in Settings names all of it",
            ["Directory", "misheard", "snippets", "styles", "switches", "shortcuts", "no dictation", "meeting", "note", "voice", "mail"].allSatisfy(WordsSheet.inside.contains), "")
    }

    private static func fill(_ store: Store, _ settings: AppSettings) {
        var quillon = VocabularyTerm(text: "Quillon", aliases: ["quill on", "killon"], fixCase: true, kind: .company)
        quillon.pinned = true
        var ilse = VocabularyTerm(text: "Ilse Brandt", aliases: ["ilsa brand"], kind: .person, note: "lives upstairs")
        ilse.voice = [0.4242, 0.1]
        ilse.voiceCount = 1
        ilse.formerNames = ["Ilse Tamsin"]
        let mail = VocabularyTerm(text: "Wojtek", source: .mail, kind: .person)
        store.saveTerms([quillon, ilse, VocabularyTerm(text: "Harborline", source: .meetings), VocabularyTerm(text: "Brindlow", enabled: false), mail])
        for _ in 0..<5 { var use = store.personal.uses[quillon.id] ?? WordUse(); use.add(at: Date()); store.personal.setUse(use, of: quillon.id) }
        _ = try? store.beginRecording(id: "words-1", targetApp: "Pad", audioFile: "none")
        store.update("words-1") { ($0.rawText, $0.cleanText, $0.status, $0.audioFile) = ("the cellar key", "The cellar key.", .done, nil) }
        store.personal.save(Snippet(phrase: "my garden address", text: "12 Orchard Row"))
        store.personal.setAbout(.working, "plants tomatoes")
        store.personal.propose([Proposal(kind: .word, text: "lighthouse", from: "wrote by mail")])
        var choices = AppChoices()
        choices.set(AppProfile(cleanup: .rewrite), for: .mail)
        choices.set(AppProfile(cleanup: .off), for: AppPlace(id: "com.example.pad", name: "Pad", kind: .notes))
        settings[.appChoices] = choices
        settings.playSounds = false
        settings[.pillPlace] = .top
        settings.setOn(.catchUp, false)
    }

    static func snapshots(_ model: AppModel, to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Never the library: it reads the keys of whoever runs this.
        let keyboard = ShortcutKeys.keyboard
        ShortcutKeys.keyboard = .init(get: { $0.defaultShortcut }, set: { _, _ in }, clear: { _ in }, take: { _ in }, release: { _ in })
        defer { ShortcutKeys.keyboard = keyboard }
        fill(model.store, model.settings)
        func draw(_ sheet: WordsSheet, _ name: String, _ height: CGFloat) {
            let view = DashboardWindow.shared.environment(sheet).tint(Theme.accent).background(Color(nsColor: .windowBackgroundColor))
            SelfTest.render(AnyView(view), size: NSSize(width: 480, height: height), to: folder.appendingPathComponent(name + ".png"))
        }
        draw(WordsSheet(.out), "words-out", 330)
        draw(WordsSheet(.back, chosen: URL(fileURLWithPath: "/tmp/My words.sottowords")), "words-in", 220)
        let added = WordsMove.bringIn(WordsFile(words: [.init(text: "Seedbook"), .init(text: "Marek", kind: .person)]), model.store, model.settings)
        draw(WordsSheet(.back, done: "Added \(added.summary)."), "words-done", 130)
    }
}
