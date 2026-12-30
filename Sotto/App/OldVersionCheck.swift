import CryptoKit
import Foundation

/// Back and forth with an older Sotto on a throwaway database: this version
/// writes one, the old app's own code changes it (`scripts/old-version`), and
/// this version looks at what came back. See `docs/four-seams.md`.
///
///     Sotto --selftest --old-version write <folder> --audio <speech with "lunch" in it>
///     (old) Sotto --selftest --visit <folder>
///     Sotto --selftest --old-version check <folder>
///
/// What only 4.2 knows is in it too: kept places, words brought in from another
/// Mac, drafts, backups by age and settings. 4.1 looks closer than 0.3.0
/// (`OldFourOne.swift`) and leaves a note, `by-4.1`, that `check` asks for.
@MainActor
enum OldVersionCheck {
    static func run(_ model: AppModel, _ step: String, _ folder: URL, check: SafetyTests.Check) async {
        let fm = FileManager.default
        let keyFile = folder.appendingPathComponent("throwaway.key")
        let own = Paths.overrideRoot
        defer { Paths.overrideRoot = own }
        if step == "write" || step == "todo-write" {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            guard !fm.fileExists(atPath: folder.appendingPathComponent("sotto.sqlite").path) else { return check("the folder is new", false, folder.path) }
            try? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.write(to: keyFile)
        }
        // Its own key, or it is not a folder this command made.
        guard let key = try? Data(contentsOf: keyFile) else { return check("a folder with a throwaway key", false, folder.path) }
        Paths.overrideRoot = folder
        try? Paths.ensure()
        guard let store = try? Store(vault: Vault(key: SymmetricKey(data: key)), url: Paths.database) else { return check("the database opens", false, "") }
        if step.hasPrefix("todo-") { return await TodoTests.oldVersion(store, model, step, check) }
        if step == "write" { write(store, model, folder, check) } else {
            await look(store, model, check)
            lookSince41(store, model, folder, key, check)
        }
    }

    private static func write(_ store: Store, _ model: AppModel, _ folder: URL, _ check: SafetyTests.Check) {
        func dictation(_ id: String, _ raw: String, swapped: String? = nil, clean: String? = nil) {
            _ = try? store.beginRecording(id: id, targetApp: "Mail", audioFile: id + ".sjournal")
            store.update(id) {
                $0.rawText = raw
                $0.swappedText = swapped
                $0.cleanText = clean
                $0.wordCount = raw.wordCount
                $0.status = .done
            }
            store.updateRun(id) { ($0.cleanup, $0.seconds) = ("used", 2) }
        }
        dictation("plain", "nothing was changed here")
        dictation("goes", "this one is deleted")
        dictation("corrected", "ship the keti build tonight", swapped: "ship the Kedi build tonight", clean: "Ship the Kedi build tonight.")
        dictation("fixed", "the boat leaves on monday", clean: "The boat leaves on Monday.")
        dictation("again", "ask keti about dinner", swapped: "ask Kedi about dinner", clean: "Ask Kedi about dinner.")
        store.saveTerms([VocabularyTerm(text: "Kedi", aliases: ["keti"], source: .manual, fixCase: true)])
        if let path = SelfTest.argument(after: "--audio"), let samples = try? SelfTest.loadAudio(URL(fileURLWithPath: path)),
            let writer = try? AudioJournalWriter(url: Paths.audioFile("again.sjournal"), vault: store.vault)
        {
            try? writer.append(samples)
            writer.close()
        }
        check("a recording to hear again", FileManager.default.fileExists(atPath: Paths.audioFile("again.sjournal").path), "")

        for id in ["notes", "same", "gone"] {
            _ = try? store.beginMeeting(id: id, micFile: "none", systemFile: "none")
            store.updateMeeting(id) {
                $0.status = .done
                $0.details.title = "Meeting \(id)"
                $0.details.autoTitle = false
                $0.details.heardAs = [id + "-1": "we take the blew boat to the island"]
                $0.micFile = nil
                $0.systemFile = nil
            }
            store.addSegment(MeetingSegment(id: id + "-1", meetingID: id, track: .mic, speaker: "me", start: 0, end: 4, text: "we take the blue boat to the island"))
            store.updateSide(id) {
                $0.own = "ask about the ferry"
                $0.lines = [
                    NoteLine(id: "1", section: MeetingKind.own, text: "ask about the ferry", state: .own),
                    NoteLine(id: "2", section: "Summary", text: "We take the blue boat.", sources: [id + "-1"]),
                ]
            }
            meetings(store, model).showNotes(id)
        }
        since41(store, model, folder, check)
        try? store.snapshot(to: folder.appendingPathComponent("backup-by-new.sqlite"))
        check("written", store.items.count == 5 && store.meetings.count == 3 && store.runs.count == 5 && store.meetingSides.count == 3, folder.path)
    }

    private static func meetings(_ store: Store, _ model: AppModel) -> MeetingController {
        MeetingController(
            store: store, vault: store.vault, settings: model.settings, models: ModelStatus(), transcriber: model.transcriber,
            cleaner: model.cleaner, backups: BackupService(store: store, settings: model.settings), permissions: model.permissions,
            voices: model.voices)
    }

    private static func look(_ store: Store, _ model: AppModel, _ check: SafetyTests.Check) async {
        func rows(_ sql: String) -> Int64 { (try? store.db.scalarInt(sql)) ?? -1 }
        check("everything is readable", store.items.map(\.id).sorted() == ["again", "by-old", "corrected", "fixed", "plain"] && !store.items.contains(where: \.unreadable), "\(store.items.map(\.id))")
        check("what the old version did not touch is as it was",
            store.item("corrected")?.rawText == "ship the keti build tonight" && store.item("corrected")?.swappedText == "ship the Kedi build tonight"
                && store.runs["corrected"]?.cleanup == "used", "")
        check("what it changed is changed", store.item("plain")?.cleanText == "Changed by the old version.", "")
        check("what it wrote is here", store.item("by-old")?.status == .done, "")
        check("what it deleted left nothing",
            rows("SELECT COUNT(*) FROM dictation_side WHERE id = 'goes'") == 0 && rows("SELECT COUNT(*) FROM meeting_side WHERE meeting_id = 'gone'") == 0
                && store.meeting("gone") == nil, "")
        let again = store.item("again")
        check("a text it heard again has no swapped words from before",
            again?.rawText.lowercased().contains("lunch") == true && again?.swappedText == nil, again?.swappedText ?? again?.rawText ?? "")
        let controller = meetings(store, model)
        let lines = store.meeting("notes").map(controller.noteLines) ?? []
        check("notes it wrote are shown, with what was typed", lines.contains { $0.text.contains("old version wrote") } && lines.contains { $0.text == "ask about the ferry" }
            && !lines.contains { $0.text.contains("blue boat") } && MeetingSide.text(lines) == store.meeting("notes")?.details.notes, "\(lines.map(\.text))")
        check("notes it did not write keep their sources",
            store.meeting("same")?.title == "Renamed by the old version" && store.side("same").lines?.last?.sources == ["same-1"], "")
        check("a meeting it saved still has the originals of its lines", store.meeting("same")?.details.heardAs?["same-1"] == "we take the blew boat to the island", "")
    }

    // MARK: Since 4.1

    private static let refused = KeptPlace(kept: "ask Kedi about dinner", reasons: [CleanupRefusal.timeout.rawValue])
    private static let put = KeptPlace(kept: "build tonight", offered: "build today", reasons: ["force"])
    private static let look: AppProfile = AppProfile(cleanup: .rewrite, finalPeriod: false)

    /// Settings as macOS keeps them, for the other version to read.
    private static func export(_ settings: AppSettings, to url: URL) {
        ((settings.defaults.persistentDomain(forName: AppSettings.selfTestSuite) ?? [:]) as NSDictionary).write(to: url, atomically: true)
    }

    private static func kept(in folder: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Paths.defaultBackupDir.path)) ?? []
        return files.filter { $0.hasPrefix(BackupService.dayPrefix) || $0.hasPrefix(BackupService.versionPrefix) }.sorted()
    }

    private static func since41(_ store: Store, _ model: AppModel, _ folder: URL, _ check: SafetyTests.Check) {
        let settings = model.settings
        store.keepPlaces([put], of: "corrected")
        store.keepPlaces([put], of: "goes")
        store.keepPlaces([refused], of: "again")
        store.updateRun("corrected") { ($0.ms, $0.cleanupFailed) = (["first": 120, "total": 700], 1) }
        store.rememberCorrection("fixed", to: "The boat leaves on Tuesday.")
        store.update("fixed") { ($0.sentText, $0.cleanText) = ($0.cleanText, "The boat leaves on Tuesday.") }
        store.answerCorrection("fixed", isAlways: false)
        store.updateSide("same") { ($0.isDraft, $0.draftTries, $0.unread) = (true, 2, [Meeting.Spot(track: 0, start: 60, end: 120)]) }

        // Never the library: it has the keys of whoever runs this.
        let keyboard = ShortcutKeys.keyboard
        ShortcutKeys.keyboard = .init(get: { $0.defaultShortcut }, set: { _, _ in }, clear: { _ in }, take: { _ in }, release: { _ in })
        defer { ShortcutKeys.keyboard = keyboard }
        let file = WordsFile(
            words: [.init(text: "Seedbook", misheard: ["seed book"], weight: 3), .init(text: "Brindlow")], snippets: [.init(phrase: "my garden address", text: "12 Orchard Row")])
        WordsMove.bringIn(file, store, settings)

        // Forty days of backups, two a day, and one from before this version.
        let backups = BackupService(store: store, settings: settings)
        for day in 1...40 {
            for hour in [2.0, 5] {
                let url = Paths.defaultBackupDir.appendingPathComponent("sotto-made-\(day)-\(Int(hour)).sqlite")
                try? Paths.ensureDirectory(Paths.defaultBackupDir)
                try? Store.copy(of: store.databasePath, to: url)
                CopyState.find(url, store.vault).note(on: url)
                try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(day) * 86_400 - hour * 600)], ofItemAtPath: url.path)
            }
        }
        settings.reset(.backedUpFor)
        BackupService.keepBeforeUpdate(store.databasePath, settings)
        _ = backups.backupNow()
        let names = kept(in: folder)
        (names as NSArray).write(to: folder.appendingPathComponent("kept.plist"), atomically: true)
        check("backups by age are there", names.filter { $0.hasPrefix(BackupService.dayPrefix) }.count > 5 && names.contains { $0.hasPrefix(BackupService.versionPrefix) }, "\(names.count)")

        // Every switch turned, and one setting of each kind.
        for feature in Feature.all { settings.setOn(feature, !feature.isOnByDefault) }
        (settings[.pillPlace], settings[.captionSize], settings[.afterPaste], settings[.notesLength]) = (.top, 30, .keepDictation, .shorter)
        settings[.appChoices] = AppChoices(groups: ["mail": look])
        // Only 4.2 knows these.
        (settings[.notesOffer], settings[.captionsAtStart], settings[.soundTestEnded]) = (.over, true, true)
        export(settings, to: folder.appendingPathComponent("settings.plist"))
        for feature in Feature.all { settings.setOn(feature, feature.isOnByDefault) }
    }

    private static func lookSince41(_ store: Store, _ model: AppModel, _ folder: URL, _ key: Data, _ check: SafetyTests.Check) {
        func rows(_ store: Store, _ sql: String) -> Int64 { (try? store.db.scalarInt(sql)) ?? -1 }
        let settings = model.settings
        let isFourOne = FileManager.default.fileExists(atPath: folder.appendingPathComponent("by-4.1").path)
        print("INFO  came back from \(isFourOne ? "4.1" : "an older version than 4.1")")
        check("what cleanup left alone went with the dictation it was about", rows(store, "SELECT COUNT(*) FROM dictation_kept WHERE id = 'goes'") == 0, "")
        check("and stays with the others", store.item("corrected").map(store.placesShown) == [put], "\(store.keptPlaces("corrected"))")
        let again = store.item("again").map(store.placesShown) ?? []
        check("a text the old version heard again shows nothing that was about the one before", again.isEmpty, "\(again)")
        check("numbers only this version has are still there", store.runs["corrected"]?.ms?["first"] == 120 && store.runs["corrected"]?.cleanupFailed == 1, "")
        check("a correction that was answered with Not Now still is", store.corrections.first { $0.id == "fixed" }?.correction.isNotNow == true && store.item("fixed")?.sentText == "The boat leaves on Monday.", "")
        let side = store.side("same")
        check("a draft is still one, and says what is missing in it", side.isDraft == true && side.draftTries == 2 && side.unread?.first?.end == 120, "\(side.isDraft ?? false)")

        let personal = store.personal
        check("words from another Mac are still known as such", personal.brought?.words.map(\.text).sorted() == ["Brindlow", "Seedbook"] && personal.snippets.count == 1, "")
        WordsMove.takeBack(store, settings)
        check("and can be taken back, except one that was changed", store.terms.map(\.text).sorted() == (isFourOne ? ["Kedi", "Seedbook"] : ["Kedi"]) && personal.snippets.isEmpty && personal.brought == nil, "\(store.terms.map(\.text))")

        let names = NSArray(contentsOf: folder.appendingPathComponent("kept.plist")) as? [String] ?? []
        let gone = Set(names).subtracting(kept(in: folder))
        check("no backup by age is gone, although the old version made its own", !names.isEmpty && gone.isEmpty, "\(gone.count) of \(names.count)")
        let backups = BackupService(store: store, settings: settings)
        _ = backups.backupNow()
        check("nor after the next one here", Set(names).isSubset(of: kept(in: folder)) && backups.lastError == nil && backups.snapshots.first?.state == .whole, backups.lastError ?? "")
        let old = backups.restorable.last { $0.url.lastPathComponent.hasPrefix(BackupService.dayPrefix) }
        let before = store.items.count
        let isBack = old.map { (try? backups.restore($0.url)) != nil && store.item("goes") != nil && store.item("corrected").map(store.placesShown) == [put] } ?? false
        check("one of them can be restored", isBack, old?.title ?? "none")
        let present = backups.replaced.first.map { (try? backups.restore($0.url)) != nil && store.items.count >= before } ?? false
        check("and what it replaced comes back", present && store.item("by-old") != nil, "\(store.items.map(\.id))")

        guard isFourOne else { return }
        // What the old version left after Delete All Data.
        if let wiped = try? Store(vault: Vault(key: SymmetricKey(data: key)), url: folder.appendingPathComponent("wiped/sotto.sqlite")) {
            let left = ["dictation", "dictation_kept", "dictation_side", "dictation_sent", "personal", "meeting", "todo"].filter { rows(wiped, "SELECT COUNT(*) FROM \($0)") != 0 }
            check("Delete All Data in the old version leaves nothing of this one", left.isEmpty && wiped.copyProblem == nil, left.joined(separator: " "))
        } else { check("a history the old version emptied opens", false, "") }
        guard let changed = NSDictionary(contentsOf: folder.appendingPathComponent("settings-back.plist")) as? [String: Any] else { return check("settings came back", false, "") }
        settings.defaults.setPersistentDomain(changed, forName: AppSettings.selfTestSuite)
        settings.values = [:]
        check("settings only this version has outlast the old one", settings[.notesOffer] == .over && settings[.captionsAtStart] && settings[.soundTestEnded], "")
        check("what was changed in the old one counts, the rest is as it was",
            settings[.pillPlace] == .cursor && settings[.captionSize] == 30 && settings[.appChoices].groups["mail"] == look && Feature.all.allSatisfy { settings.isOn($0) != $0.isOnByDefault }, "")
        for feature in Feature.all { settings.setOn(feature, feature.isOnByDefault) }
    }
}
