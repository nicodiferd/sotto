import Combine
import Foundation

/// What happens to a dictation when something goes wrong: a crash, no speech
/// model, a full disk, Escape at a bad moment, another version of Sotto.
/// The parts are the made-up ones of `DictationTests`.
@MainActor
enum RecoveryTests {
    typealias Desk = DictationTests.Desk

    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let settings = model.settings
        let saved = (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled, settings.audioRetention)
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = (false, false, false, false, false)
        defer {
            (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled, settings.audioRetention) = saved
            OutputService.outlet = OutputService.system
        }
        await byHand(model, check)
        await withoutModel(model, check)
        await fullDisk(model, check)
        await fullDiskInMeeting(model, check)
        await notices(model, check)
        await transcribeAgain(model, check)
        await otherVersion(model, check)
        await escapeSwitch(model, check)
        await otherSpeechModel(model, check)
        await brokenJournal(model, check)
        await samePlaceAgain(model, check)
        codingApps(model, check)
    }

    /// A dictation as a crash leaves it, with its sound on disk.
    private static func leave(_ desk: Desk, _ id: String, daysAgo: Double = 0, status: Dictation.Status = .transcribing) {
        let file = id + ".sjournal"
        _ = try? desk.store.beginRecording(id: id, targetApp: "Mail", audioFile: file)
        if let writer = try? AudioJournalWriter(url: Paths.audioFile(file), vault: desk.store.vault) {
            try? writer.append((0..<16_000).map { Float(sin(Double($0) * 0.1)) * 0.3 })
            writer.close()
        }
        let date = Date().addingTimeInterval(-daysAgo * 86_400)
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: Paths.audioFile(file).path)
        desk.store.update(id) {
            $0.createdAt = date
            $0.status = status
        }
    }

    private static func hasAudio(_ id: String) -> Bool { FileManager.default.fileExists(atPath: Paths.audioFile(id + ".sjournal").path) }

    /// Hears a text per dictation, after a delay of its own.
    private static func hears(_ desk: Desk, _ texts: [String: (text: String, after: Double)]) {
        desk.controller.chain.steps[.hear] = { draft, _ in
            let known = texts[draft.id]
            await DictationTests.pause(known?.after ?? 0.02)
            var draft = draft
            draft.heard = known?.text ?? ""
            return draft
        }
    }

    // MARK: Recovery

    private static func byHand(_ model: AppModel, _ check: SafetyTests.Check) async {
        model.settings.audioRetention = .untilTranscribed
        guard let desk = try? Desk(model) else { return check("a recovery desk", false, "") }
        leave(desk, "r-second")
        leave(desk, "r-first")
        hears(desk, ["r-first": ("the first", 1), "r-second": ("the second", 0.02)])
        let recovery = Task { await desk.controller.recoverUnfinished() }
        await DictationTests.pause(0.2)
        desk.controller.retranscribe("r-second")
        await DictationTests.wait { desk.store.item("r-second")?.status == .done }
        let before = desk.store.item("r-second")?.rawText
        await recovery.value
        check("recovery leaves alone what was transcribed by hand meanwhile",
            before == "the second" && desk.store.item("r-second")?.rawText == "the second" && desk.store.item("r-first")?.rawText == "the first",
            "\(desk.store.items.map(\.id))")

        // Up to 0.3 Transcribe Again could be killed with the old text still in the row.
        desk.store.update("r-second") {
            $0.status = .transcribing
            $0.cleanText = "The second, by hand."
        }
        await desk.controller.recoverUnfinished()
        check("a dictation that has a text is never deleted", desk.store.item("r-second")?.cleanText == "The second, by hand." && desk.store.item("r-second")?.status == .done, "")
    }

    private static func withoutModel(_ model: AppModel, _ check: SafetyTests.Check) async {
        model.settings.audioRetention = .untilTranscribed
        guard let desk = try? Desk(model) else { return check("a recovery desk", false, "") }
        leave(desk, "r-away", daysAgo: 8)
        let speech = HearStep.run
        // The real step with a speech model that was never loaded.
        desk.controller.chain.steps[.hear] = { draft, tools in
            var draft = await speech(draft, tools)
            if draft.problem == nil { draft.problem = "it did hear something" }
            return draft
        }
        desk.models.speech = .failed("damaged")
        await desk.controller.recoverUnfinished()
        let waits = desk.store.item("r-away")?.status == .transcribing && hasAudio("r-away")
        desk.models.speech = .ready
        await desk.controller.recoverUnfinished()
        check("without a speech model a dictation waits, with its audio",
            waits && desk.store.item("r-away")?.status == .transcribing && hasAudio("r-away"), "\(String(describing: desk.store.item("r-away")?.status))")
        hears(desk, ["r-away": ("back from the trip", 0.02)])
        await desk.controller.recoverUnfinished()
        check("and is recovered once there is one", desk.store.item("r-away")?.rawText == "back from the trip" && desk.store.item("r-away")?.recovered == true, "")

        leave(desk, "r-broken", daysAgo: 8)
        desk.controller.chain.steps[.hear] = { draft, _ in
            var draft = draft
            draft.problem = "it broke"
            return draft
        }
        var said: [String] = []
        let watch = desk.controller.$phase.sink { if case .notice(let text) = $0 { said.append(text) } }
        await DictationTests.wait(4) { desk.controller.phase == .idle }
        await desk.controller.recoverUnfinished()
        await DictationTests.wait(4) { said.contains { $0.contains("could not be recovered") } }
        check("the week for its audio starts when it failed", desk.store.item("r-broken")?.status == .failed && hasAudio("r-broken"), "")
        check("a failed recovery is said", said.contains { $0.contains("could not be recovered") }, "\(said)")
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 86_400)], ofItemAtPath: Paths.audioFile("r-broken.sjournal").path)
        desk.controller.sweepAudio()
        check("and ends after a week", !hasAudio("r-broken"), "")
        watch.cancel()
    }

    // MARK: A full disk

    private static func fullDisk(_ model: AppModel, _ check: SafetyTests.Check) async {
        model.settings.audioRetention = .untilTranscribed
        let url = Paths.root.appendingPathComponent("full-disk.sqlite")
        guard let desk = try? Desk(model, database: url) else { return check("a recovery desk", false, "") }
        func fill(when status: String) {
            _ = try? desk.store.db.exec(
                "CREATE TRIGGER full_disk BEFORE INSERT ON dictation WHEN NEW.status IN (\(status)) BEGIN SELECT RAISE(ABORT, 'full'); END")
        }
        func makeRoom() { _ = try? desk.store.db.exec("DROP TRIGGER IF EXISTS full_disk") }

        fill(when: "'cleaning'")
        desk.hears(["there was room again later"])
        await desk.dictate()
        await desk.settle()
        try? desk.store.reload()
        check("an original that could not be saved at first is saved in the end",
            desk.store.items.first?.rawText == "there was room again later" && desk.store.items.first?.status == .done, desk.store.items.first?.rawText ?? "none")
        makeRoom()

        fill(when: "'cleaning', 'done'")
        var said: [String] = []
        let watch = desk.controller.$phase.sink { if case .notice(let text) = $0 { said.append(text) } }
        desk.hears(["no room at all"])
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait(4) { said.contains { $0.contains("Could not be saved") } }
        let id = desk.store.items.first?.id ?? ""
        check("a text that cannot be saved is pasted, and its audio stays",
            desk.pasted.last?.text == "no room at all" && desk.store.item(id)?.status.isFinished == false && hasAudio(id), "\(String(describing: desk.store.item(id)?.status))")
        check("and it is said", said.contains { $0.contains("Could not be saved") }, "\(said)")
        makeRoom()
        watch.cancel()
        if let next = try? Desk(model, database: url) {
            hears(next, [id: ("no room at all", 0.02)])
            await next.controller.recoverUnfinished()
            check("the next launch gets it from the audio", next.store.item(id)?.rawText == "no room at all" && next.store.item(id)?.status == .done, "")
        }

        // The table 0.3 does not have must not take the original down with it.
        guard let other = try? Desk(model) else { return }
        _ = try? other.store.db.exec("DROP TABLE dictation_side")
        other.controller.chain.steps[.hear] = { draft, _ in
            var draft = draft
            HearStep.take(DictationTests.swapped(), into: &draft)
            return draft
        }
        await other.dictate()
        await other.settle()
        check("the original does not depend on the swapped text", other.store.items.first?.rawText == "ship the keti build tonight" && other.store.items.first?.status == .done, "")

        leave(desk, "r-silent")
        desk.store.update("r-silent") { $0.status = .done }
        desk.controller.sweepAudio()
        check("a dictation without a text keeps its audio", hasAudio("r-silent"), "")
        desk.store.delete("r-silent")
    }

    private static func fullDiskInMeeting(_ model: AppModel, _ check: SafetyTests.Check) async {
        let speech = model.models.speech
        let store = model.store
        model.models.speech = .ready
        model.meetings.savedSource = { _, _ in nil }
        model.meetings.savedTranscript = { _, _ in DictationTests.swapped() }
        defer {
            model.meetings.savedTranscript = nil
            model.meetings.savedSource = nil
            model.models.speech = speech
        }
        let id = SafetyTests.interrupted(model, SafetyTests.sound(6, at: [1]))
        // The meeting itself cannot be written, its lines could.
        _ = try? store.db.exec("CREATE TRIGGER full_disk BEFORE INSERT ON meeting BEGIN SELECT RAISE(ABORT, 'full'); END")
        await model.meetings.recoverUnfinished()
        let bare = store.segments(of: id).filter { store.meeting(id)?.details.heardAs?[$0.id] == nil }.count
        _ = try? store.db.exec("DROP TRIGGER full_disk")
        await model.meetings.recoverUnfinished()
        check("a meeting line is not saved without its original",
            bare == 0 && store.segments(of: id).count == 1 && store.meeting(id)?.details.heardAs?.values.map { $0 } == ["ship the keti build tonight"],
            "\(bare) without, \(store.segments(of: id).count) lines")
        store.deleteMeeting(id)
    }

    // MARK: What the owner is told

    private static func notices(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a recovery desk", false, "") }
        var shown: [(phase: DictationController.Phase, at: Date)] = []
        let watch = desk.controller.$phase.sink { shown.append(($0, Date())) }
        var calls = 0
        desk.controller.chain.steps[.hear] = { draft, _ in
            calls += 1
            var draft = draft
            if calls == 1 { draft.problem = "it broke" } else { draft.heard = "the second" }
            return draft
        }
        await desk.dictate()
        await DictationTests.pause(0.05)
        // Longer than a notice stays.
        await desk.dictate(holding: 3)
        await desk.settle()
        func at() -> Int? { shown.firstIndex { if case .notice(let text) = $0.phase { return text.contains("earlier") } else { return false } } }
        await DictationTests.wait(6) { at() != nil }
        await DictationTests.wait(6) { desk.controller.phase == .idle }
        let place = at()
        let seconds = place.flatMap { $0 + 1 < shown.count ? shown[$0 + 1].at.timeIntervalSince(shown[$0].at) : nil } ?? 0
        check("a dictation that failed during the next recording is still told",
            desk.pasted.map(\.text) == ["the second"] && place != nil, "\(shown.map(\.phase))")
        check("for as long as any other notice", seconds > 2, String(format: "%.1f s", seconds))
        watch.cancel()
    }

    // MARK: Transcribe Again

    private static func transcribeAgain(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        settings.audioRetention = .thirtyDays
        guard let desk = try? Desk(model) else { return check("a recovery desk", false, "") }
        leave(desk, "r-old", daysAgo: 10)
        desk.store.update("r-old") {
            $0.rawText = "the old words"
            $0.cleanText = "The old words, by hand."
            $0.status = .done
        }
        let before = desk.store.item("r-old")
        func isKept() -> Bool { desk.store.item("r-old") == before && hasAudio("r-old") }

        hears(desk, ["r-old": ("new words", 0.4)])
        desk.controller.retranscribe("r-old")
        await DictationTests.pause(0.1)
        check("while it is heard again the text stays", isKept(), "")
        desk.controller.cancel()
        await desk.settle()
        check("Escape while it is heard again leaves the text", isKept(), desk.store.item("r-old")?.deliveredText ?? "")

        hears(desk, ["r-old": ("new words", 0.02)])
        var cleaning = false
        desk.controller.chain.steps[.cleanup] = { draft, _ in
            cleaning = true
            await DictationTests.pause(1)
            return draft
        }
        desk.controller.retranscribe("r-old")
        await DictationTests.wait { cleaning }
        check("a crash in the middle would leave it too", isKept(), "")
        desk.controller.cancel()
        await desk.settle()
        check("and so does Escape during cleanup", isKept(), desk.store.item("r-old")?.deliveredText ?? "")
        desk.controller.chain.steps[.cleanup] = { draft, _ in draft }

        hears(desk, [:])
        desk.controller.retranscribe("r-old")
        await desk.settle()
        check("hearing nothing leaves text and audio", isKept(), "\(String(describing: desk.store.item("r-old")?.status))")
        desk.controller.chain.steps[.hear] = { draft, _ in
            var draft = draft
            draft.problem = "it broke"
            return draft
        }
        desk.controller.retranscribe("r-old")
        await desk.settle()
        check("so does an error", isKept(), "\(String(describing: desk.store.item("r-old")?.status))")

        hears(desk, ["r-old": ("new words", 0.02)])
        desk.controller.retranscribe("r-old")
        await desk.settle()
        check("a new text takes its place", desk.store.item("r-old")?.rawText == "new words" && desk.store.item("r-old")?.cleanText == nil && desk.store.item("r-old")?.status == .done, "")
        desk.store.delete("r-old")
    }

    // MARK: 0.3.0 in between

    private static func otherVersion(_ model: AppModel, _ check: SafetyTests.Check) async {
        let store = model.store
        _ = try? store.beginRecording(id: "r-between", targetApp: "Mail", audioFile: "none")
        store.update("r-between") {
            $0.rawText = "ship the keti build tonight"
            $0.swappedText = "ship the Kedi build tonight"
            $0.status = .done
        }
        try? store.reload()
        let there = store.item("r-between")?.swappedText == "ship the Kedi build tonight"
        // 0.3.0 saves a row without touching the table beside it.
        if let sealed = try? store.vault.seal("something else entirely", context: "r-between:raw") {
            try? store.db.run("UPDATE dictation SET raw_enc = ? WHERE id = 'r-between'", [.blob(sealed)])
        }
        try? store.reload()
        check("swapped words of an original that is gone are not used", there && store.item("r-between")?.swappedText == nil, store.item("r-between")?.swappedText ?? "")
        store.delete("r-between")

        _ = try? store.beginMeeting(id: "r-notes", micFile: "none", systemFile: "none")
        store.updateMeeting("r-notes") { $0.status = .done }
        store.updateSide("r-notes") {
            $0.lines = [
                NoteLine(id: "1", section: MeetingKind.own, text: "ask about the ferry", state: .own),
                NoteLine(id: "2", section: "Summary", text: "We take the blue boat to the island."),
                NoteLine(id: "3", section: MeetingKind.decisions, text: "The boat leaves at nine, not ten", state: .edited, original: "The boat leaves at ten"),
            ]
        }
        model.meetings.showNotes("r-notes")
        try? store.reload()
        let same = store.side("r-notes").lines?.map(\.id) == ["1", "2", "3"]
        store.updateMeeting("r-notes") { $0.details.notes = "## Summary\nThe other version wrote about the harbor." }
        try? store.reload()
        let lines = store.meeting("r-notes").map(model.meetings.noteLines) ?? []
        let notes = store.meeting("r-notes")?.details.notes ?? ""
        check("notes another version wrote are shown, with what the owner wrote",
            same && lines.contains { $0.text.contains("harbor") } && !lines.contains { $0.text.contains("blue boat") }
                && lines.filter { $0.text == "ask about the ferry" }.count == 1 && lines.contains { $0.text == "The boat leaves at nine, not ten" }, "\(lines.map(\.text))")
        check("and are the same in search, copies and on the page", MeetingSide.text(lines) == notes && notes.contains("harbor"), notes)
        store.deleteMeeting("r-notes")
    }

    // MARK: Escape

    private static func escapeSwitch(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        guard let desk = try? Desk(model) else { return check("a recovery desk", false, "") }
        let was = settings.isOn(.pillEscapeStops)
        settings.setOn(.pillEscapeStops, false)
        defer { settings.setOn(.pillEscapeStops, was) }
        var escape: [Bool] = []
        desk.controller.onCancellable = { escape.append($0) }
        desk.hears(["goes on regardless"], after: 0.4)
        await desk.dictate()
        await DictationTests.wait { !desk.controller.isRecording }
        let released = escape
        desk.controller.cancel()
        await desk.settle()
        check("with its switch off, Escape belongs to the app in front after the release, as in 0.3.0",
            released == [true, false] && escape == released && desk.pasted.map(\.text) == ["goes on regardless"], "\(escape), \(desk.pasted.map(\.text))")
    }

    // MARK: The recording on a full disk

    private static func brokenJournal(_ model: AppModel, _ check: SafetyTests.Check) async {
        let url = Paths.audioFile("r-full.sjournal")
        let second = (0..<16_000).map { Float(sin(Double($0) * 0.05)) * 0.5 }
        guard let writer = try? AudioJournalWriter(url: url, vault: model.vault) else { return check("a journal", false, "") }
        try? writer.append(second)
        // The disk takes half a chunk, and no more.
        writer.writeRecord = { data in
            try writer.writeForTest(data.prefix(data.count / 2))
            throw SottoError.message("full")
        }
        let failed = (try? writer.append(second)) == nil
        writer.writeRecord = nil
        try? writer.append(second + second)
        writer.close()
        check("half a chunk does not hide what is written after it", failed && (try? AudioJournal.read(url: url, vault: model.vault))?.count == 48_000,
            "\((try? AudioJournal.read(url: url, vault: model.vault))?.count ?? -1)")
        try? FileManager.default.removeItem(at: url)

        func words(_ whole: Bool, _ pasted: Bool, _ copied: Bool = true) -> String { DictationController.notSaved(isAudioWhole: whole, isPasted: pasted, isCopied: copied).now }
        check("only what is on the disk is promised",
            words(true, true).contains("audio is kept") && ![words(false, true), words(false, false), words(false, false, false)].contains { $0.contains("audio") }
                && words(false, false).contains("only on the clipboard") && words(false, true).contains("only where it was pasted"), words(false, true))

        guard let desk = try? Desk(model) else { return }
        let after = DictationController.saveAgainAfter
        DictationController.saveAgainAfter = 0.2
        defer { DictationController.saveAgainAfter = after }
        _ = try? desk.store.db.exec("CREATE TRIGGER full_disk BEFORE INSERT ON dictation WHEN NEW.status IN ('cleaning', 'done') BEGIN SELECT RAISE(ABORT, 'full'); END")
        desk.hears(["kept in memory"])
        await desk.dictate()
        await desk.settle()
        let before = desk.store.items.first?.status
        _ = try? desk.store.db.exec("DROP TRIGGER full_disk")
        await DictationTests.wait(4) { desk.store.items.first?.status == .done }
        try? desk.store.reload()
        check("a text that could not be saved is saved once there is room", before != .done && desk.store.items.first?.rawText == "kept in memory", "")
    }

    // MARK: Two speech models

    private static func otherSpeechModel(_ model: AppModel, _ check: SafetyTests.Check) async {
        let own = model.speechModels
        let (speech, name, next) = (model.models.speech, model.models.speechName, model.models.nextSpeech)
        let was = model.settings.isOn(.ultraModel)
        defer {
            model.speechModels = own
            (model.models.speech, model.models.speechName, model.models.nextSpeech) = (speech, name, next)
            model.settings.setOn(.ultraModel, was)
        }
        model.settings.setOn(.ultraModel, true)
        // Said in a plain sentence, not in the library's words.
        let damaged = ModelTrouble.sentence(SottoError.message("damaged"), .speech)
        var broken: Set<Transcriber.Model> = [.ultra]
        var there: Set<Transcriber.Model> = [.v3, .ultra]
        var tried: [Transcriber.Model] = []
        model.speechModels = (isThere: { there.contains($0) }, use: { which, _ in
            tried.append(which)
            if broken.contains(which) { throw SottoError.message("damaged") }
        })
        func launch() async {
            (model.models.speech, model.models.nextSpeech, model.models.speechName) = (.notDownloaded, .notDownloaded, "")
            tried = []
            await model.loadSpeechModel()
        }
        await launch()
        check("a better model that does not start leaves the other one to dictate with",
            model.models.speech == .ready && model.models.speechName == Transcriber.Model.v3.title && model.models.nextSpeech == .failed(damaged), "\(model.models.speech)")
        let soon = tried.count
        await model.retrySpeechModel(isOnlineAgain: false)
        await model.retrySpeechModel(isOnlineAgain: true)
        let quiet = tried.count == soon
        broken = []
        await model.retrySpeechModel(isOnlineAgain: true, now: Date().addingTimeInterval(700))
        check("it is tried again later, not all the time", quiet && model.models.speechName == Transcriber.Model.ultra.title && model.models.nextSpeech == .notDownloaded, "\(tried)")
        // The first start of 0.4 without a network.
        there = [.v3]
        broken = [.ultra]
        await launch()
        await model.changeSpeechModel()
        let said = model.models.nextSpeech
        await model.retrySpeechModel(isOnlineAgain: false, now: Date().addingTimeInterval(3_600))
        let waits = tried == [.v3, .ultra]
        broken = []
        await model.retrySpeechModel(isOnlineAgain: false, now: Date().addingTimeInterval(90_000))
        check("a download that failed is known, and tried again the next day",
            said == .failed(damaged) && waits && model.models.speechName == Transcriber.Model.ultra.title, "\(tried)")
        broken = [.v3, .ultra]
        there = [.v3, .ultra]
        await launch()
        check("when none starts it says so", model.models.speech == .failed(damaged) && tried == [.ultra, .v3], "\(tried)")
        model.settings.setOn(.ultraModel, false)
        broken = [.ultra]
        await launch()
        await model.changeSpeechModel()
        check("the switch off means 0.3's model and no complaint", model.models.speechName == Transcriber.Model.v3.title && tried == [.v3] && model.models.nextSpeech == .notDownloaded, "\(tried)")
    }

    // MARK: The same place again

    /// Polish Again, Transcribe Again and a recovery treat a text the way it
    /// was treated the first time, also for the app it went to.
    private static func samePlaceAgain(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        settings.audioRetention = .forever
        settings.cleanupEnabled = true
        guard let desk = try? Desk(model) else { return check("a recovery desk", false, "") }
        desk.models.polish = .ready
        let places = AppPlaces(store: desk.store, settings: settings)
        desk.controller.completeContext = { context in
            var context = context
            context.profile = places.profile(for: context)
            return context
        }
        // The model changes nothing here. The app's own rules still apply.
        desk.controller.chain.steps[.cleanup] = { draft, _ in
            var draft = draft
            if let profile = draft.context.profile { draft.fixed = profile.finish(draft.text, said: draft.heard) }
            return draft
        }
        let said: [(AppKind?, String)] = [
            (.terminal, "run git commit dash m fix the login in source slash components"), (.terminal, "npm install dash dash save dev eslint"),
            (.code, "open index dot t s and add a comment"), (.code, "rename it to user underscore id everywhere"),
            (.assistant, "look at source slash app slash main dot swift first"), (.assistant, "use dash dash dry dash run before you delete anything"),
            (.terminal, "cd tilde slash projects slash garden"), (.code, "the flag is dash dash no dash cache"),
            (.terminal, "curl localhost colon 3000 slash health"), (.assistant, "add read me dot m d to the list"),
            (.mail, "the dash between the two dates is too long."), (.mail, "send it to the address on the slash page."),
            (.notes, "buy eggs, milk and a slash of paint."), (.other, "he made a dash for the door."),
            (nil, "we need a dot on the map in the source of the river."), (.browser, "the underscore is hard to read."),
            (.chat, "on my way, ten minutes."), (.chat, "yes please. Bring the blue one."), (.chat, "can you call me when you are there?"),
            (.chat, "source slash components is the right folder."),
        ]
        var differs: [String] = []
        for (index, (kind, text)) in said.enumerated() {
            let id = "r-place-\(index)"
            leave(desk, id)
            desk.store.updateRun(id) { $0.appKind = kind?.rawValue }
            hears(desk, [id: (text, 0)])
            // As at the first delivery, with the app in front.
            var context = DictationContext(appName: "An app", bundleID: "com.example.\(index)", appKind: kind)
            context.profile = places.profile(for: context)
            var draft = Draft(id: id)
            (draft.heard, draft.context) = (text, context)
            let tools = DictationTools(store: desk.store, settings: settings, models: desk.models, transcriber: model.transcriber, cleaner: model.cleaner)
            for step in [DictationChain.Name.spokenForms, .directory, .cleanup] { draft = await desk.controller.chain.run(step, draft, tools) }
            let first = draft.text
            func now() -> String { desk.store.item(id)?.deliveredText ?? "" }
            await desk.controller.recoverUnfinished()
            if now() != first { differs.append("recovered: \(now())") }
            desk.controller.repolish(id)
            await desk.settle()
            if now() != first { differs.append("polished: \(now())") }
            desk.controller.retranscribe(id)
            await desk.settle()
            if now() != first { differs.append("heard again: \(now())") }
            desk.store.delete(id)
        }
        check("doing it again treats a text the way it was treated the first time", differs.isEmpty, "\(differs.count): \(differs.prefix(4))")
        desk.controller.contextSource = { ContextReading(DictationContext(appName: "Orca", bundleID: "com.stablyai.orca", appKind: .code)) }
        desk.controller.hotkeyDown()
        check("the kind of app is saved while the recording runs", desk.controller.recordingID.flatMap { desk.store.runs[$0]?.appKind } == "code", "")
        desk.controller.discard()
        desk.controller.hotkeyUp()
        settings.cleanupEnabled = false
    }

    // MARK: Orca and the like

    private static func codingApps(_ model: AppModel, _ check: SafetyTests.Check) {
        let agents = [
            "com.stablyai.orca", "com.openai.codex", "com.anthropic.claudefordesktop", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders",
            "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.googlecode.iterm2", "com.apple.Terminal", "com.mitchellh.ghostty",
            "dev.warp.Warp-Stable", "dev.zed.Zed", "com.apple.dt.Xcode", "com.jetbrains.pycharm",
        ]
        let missing = agents.filter { AppGroup(AppKind(bundleID: $0)) != .agents }
        check("Orca and other apps for coding with agents count as such", missing.isEmpty, "\(missing)")
        let others = ["com.stablyai", "com.example.orca", "com.apple.mail", "com.apple.Safari", "com.hnc.Discord", "md.obsidian", "dev.kedi.app"]
        check("and others do not", others.allSatisfy { AppGroup(AppKind(bundleID: $0)) != .agents }, "")

        // Its terminals are drawn on a web page, behind a hidden field.
        func read(_ field: CursorTests.FakeNode) -> DictationContext {
            let reading = ContextReading(DictationContext(bundleID: "com.stablyai.orca", appKind: AppKind(bundleID: "com.stablyai.orca")))
            ContextReader.look(CursorTests.FakeNode("AXApplication"), field: field, bundleID: "com.stablyai.orca", names: false, until: Date().addingTimeInterval(5), reading)
            return reading.current
        }
        let terminal = CursorTests.FakeNode("AXTextArea", "half of what was typed before")
        terminal.strings["AXDOMClassList"] = "xterm-helper-textarea"
        let named = CursorTests.FakeNode("AXTextArea", "ls")
        named.strings["AXDescription"] = "Terminal input"
        let composer = CursorTests.FakeNode("AXTextArea", "please look at ")
        composer.strings["AXDescription"] = "Message the agent about terminal input"
        let (one, two, three) = (read(terminal), read(named), read(composer))
        check("a terminal in Orca is a terminal, and its hidden field is not read",
            one.appKind == .terminal && one.before == nil && two.appKind == .terminal && two.before == nil, "\(String(describing: one.appKind)), \(one.before ?? "nil")")
        check("where one writes to an agent in Orca, the text around is", three.appKind == .code && three.before == "please look at ", three.before ?? "nil")
    }
}
