import AVFoundation
import Foundation

/// The way of a dictation from key down to paste, with a microphone, a speech
/// model and an app in front that are all made up. Nothing is really pasted.
@MainActor
enum DictationTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let settings = model.settings
        let saved = (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled)
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled) = (false, false, false, false)
        defer {
            (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = saved
            OutputService.outlet = OutputService.system
        }
        await original(model, check)
        await meetingOriginal(model, check)
        await twoInARow(model, check)
        await stopping(model, check)
        await quitting(model, check)
        await numbers(model, check)
        await context(check)
        seams(model, check)
        refusals(check)
    }

    // MARK: Made-up parts

    final class Microphone: DictationMicrophone {
        var access: AVAuthorizationStatus { .authorized }
        var usedChosenMicrophone = true
        var onLevel: ((MicSound) -> Void)?
        private var writer: AudioJournalWriter?
        private var started = Date()

        func start(writer: AudioJournalWriter?, microphone: String) throws {
            self.writer = writer
            started = Date()
            DispatchQueue.main.async { [weak self] in self?.onLevel?(MicSound(level: 0.6)) }
        }

        func stop() -> [Float] {
            // At least half a second, so that a busy Mac does not turn it into a tap.
            let count = max(8_000, Int(Date().timeIntervalSince(started) * 16_000))
            let samples = (0..<count).map { Float(sin(Double($0) * 0.1)) * 0.3 }
            try? writer?.append(samples)
            writer?.close()
            writer = nil
            return samples
        }
    }

    /// A controller on a database of its own, and what it pasted.
    @MainActor
    final class Desk {
        let store: Store
        let controller: DictationController
        let models = ModelStatus()
        var pasted: [(text: String, at: Date)] = []
        var clipboard = ""

        init(_ model: AppModel, database: URL? = nil, recorder: DictationMicrophone = Microphone()) throws {
            let url = database ?? Paths.root.appendingPathComponent("desk-\(UUID().uuidString).sqlite")
            store = try Store(vault: model.vault, url: url)
            controller = DictationController(
                store: store, vault: model.vault, settings: model.settings, models: models, transcriber: model.transcriber,
                cleaner: model.cleaner, backups: BackupService(store: store, settings: model.settings),
                permissions: model.permissions, voices: model.voices, recorder: recorder)
            models.speech = .ready
            OutputService.outlet = .init(
                canPaste: { true }, copy: { [weak self] in self?.clipboard = $0 },
                paste: { [weak self] in
                    guard let self else { return false }
                    self.pasted.append((self.clipboard, Date()))
                    return true
                })
        }

        /// Hears these texts, one per dictation, each after a delay.
        func hears(_ texts: [String], after seconds: Double = 0.02) {
            var left = texts[...]
            controller.chain.steps[.hear] = { draft, _ in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                var draft = draft
                draft.heard = left.popFirst() ?? ""
                return draft
            }
        }

        func dictate(holding seconds: Double = 0.4) async {
            controller.hotkeyDown()
            await pause(seconds)
            controller.hotkeyUp()
        }

        func settle() async { await wait { !self.controller.isBusy } }
    }

    static func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    @discardableResult
    static func wait(_ limit: Double = 10, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(limit)
        while !done(), Date() < end { await pause(0.01) }
        return done()
    }

    static func swapped() -> Transcriber.Heard {
        Transcriber.Heard(
            text: "ship the Kedi build tonight", words: [], unswapped: "ship the keti build tonight", swaps: [.init(heard: "keti", wanted: "Kedi")])
    }

    // MARK: The original

    private static func original(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a dictation desk", false, "") }
        model.settings.cleanupEnabled = false
        desk.controller.chain.steps[.hear] = { draft, _ in
            var draft = draft
            HearStep.take(swapped(), into: &draft)
            return draft
        }
        await desk.dictate()
        await desk.settle()
        let item = desk.store.items.first
        check("a word swapped by sound leaves the original as it was heard",
            item?.rawText == "ship the keti build tonight" && item?.cleanText == "ship the Kedi build tonight", "\(item?.rawText ?? "none")")
        check("the swapped text is what gets pasted", desk.pasted.map(\.text) == ["ship the Kedi build tonight"], "")
        check("search finds a dictation by both", desk.store.search("keti").count == 1 && desk.store.search("Kedi").count == 1, "")
        try? desk.store.reload()
        check("both are there after a restart",
            desk.store.items.first?.rawText == "ship the keti build tonight" && desk.store.items.first?.swappedText == "ship the Kedi build tonight", "")

        // Polish Again starts from the swapped text, or it would undo the swap.
        model.settings.cleanupEnabled = true
        desk.models.polish = .ready
        var asked = ""
        desk.controller.chain.steps[.cleanup] = { draft, _ in
            asked = draft.text
            var draft = draft
            draft.cleaned = "Ship the Kedi build tonight."
            return draft
        }
        if let id = item?.id { desk.controller.repolish(id) }
        await desk.settle()
        check("Polish Again keeps the swap and the original",
            asked == "ship the Kedi build tonight" && desk.store.items.first?.cleanText == "Ship the Kedi build tonight."
                && desk.store.items.first?.rawText == "ship the keti build tonight", asked)
    }

    private static func meetingOriginal(_ model: AppModel, _ check: SafetyTests.Check) async {
        let speech = model.models.speech
        model.models.speech = .ready
        model.meetings.savedSource = { _, _ in nil }
        model.meetings.savedTranscript = { _, _ in swapped() }
        defer {
            model.meetings.savedTranscript = nil
            model.meetings.savedSource = nil
            model.models.speech = speech
        }
        let id = SafetyTests.interrupted(model, SafetyTests.sound(6, at: [1]))
        await model.meetings.recoverUnfinished()
        let lines = model.store.segments(of: id)
        check("a meeting line keeps what was heard before a swap",
            lines.map(\.text) == ["ship the Kedi build tonight"]
                && model.store.meeting(id)?.details.heardAs == lines.first.map { [$0.id: "ship the keti build tonight"] }, "\(lines.count) lines")
        let (first, now, both) = (model.store.index.searchNow("keti").hits, model.store.index.searchNow("Kedi").hits, model.store.index.searchNow("ship build").hits)
        check("search finds the line by both, once",
            [first, now, both].allSatisfy { hits in hits.filter { $0.itemID == id }.map(\.line) == lines.map(\.id) }, "\(first.count), \(now.count), \(both.count)")
        check("what was first heard is no line of its own",
            model.store.index.inspect { $0.lines(of: "m:" + id).filter { $0.hit.field == .original }.isEmpty }, "")
        let old = Data(#"{"title":"Sync","autoTitle":false,"people":[],"speakerNames":{}}"#.utf8)
        check("meetings saved before that still load", (try? JSONDecoder().decode(Meeting.Details.self, from: old))?.heardAs == nil, "")
        model.store.deleteMeeting(id)
    }

    // MARK: One after the other

    private static func twoInARow(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a dictation desk", false, "") }
        model.settings.cleanupEnabled = false
        desk.hears(["first", "second"])
        await desk.dictate()
        await pause(0.1)
        desk.controller.hotkeyDown()
        check("recording starts at once, 100 ms after the last one", desk.controller.isRecording && desk.controller.phase == .recording, "")
        // Long enough for the first to be ready.
        await pause(0.7)
        let early = desk.pasted.count
        let released = Date()
        desk.controller.hotkeyUp()
        await desk.settle()
        check("nothing is pasted while the trigger is held", early == 0 && desk.pasted.allSatisfy { $0.at >= released }, "\(early) early")
        check("two dictations 100 ms apart both arrive, in order", desk.pasted.map(\.text) == ["first", "second"], "\(desk.pasted.map(\.text))")
        check("the first is read from the clipboard before the second replaces it",
            desk.pasted.count == 2 && desk.pasted[1].at.timeIntervalSince(desk.pasted[0].at) >= 0.3, "")
        check("both are saved", desk.store.items.map(\.rawText) == ["second", "first"] && desk.store.items.allSatisfy { $0.status == .done && $0.pasted }, "")

        // A slow one does not let a quick one pass.
        var calls = 0
        desk.controller.chain.steps[.hear] = { draft, _ in
            calls += 1
            let isFirst = calls == 1
            await pause(isFirst ? 0.8 : 0.01)
            var draft = draft
            draft.heard = isFirst ? "slow" : "quick"
            return draft
        }
        desk.pasted = []
        await desk.dictate()
        await pause(0.3)
        check("work goes on while nothing records", desk.controller.phase == .transcribing && desk.controller.isBusy && !desk.controller.isRecording, "\(desk.controller.phase)")
        await desk.dictate()
        await desk.settle()
        check("texts arrive in the order they were spoken", desk.pasted.map(\.text) == ["slow", "quick"], "\(desk.pasted.map(\.text))")
        await wait { desk.controller.phase == .idle }
        check("afterwards everything is quiet", desk.controller.phase == .idle && !desk.controller.isBusy, "")
    }

    private static func stopping(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a dictation desk", false, "") }
        desk.hears(["um keep this one", "and this one", "the next one"])
        var cleaning = false
        desk.controller.chain.steps[.cleanup] = { draft, _ in
            guard draft.heard != "the next one" else { return draft }
            cleaning = true
            await pause(5)
            var draft = draft
            draft.cleaned = "never seen"
            return draft
        }
        var escape: [Bool] = []
        desk.controller.onCancellable = { escape.append($0) }
        await desk.dictate()
        await pause(0.25)
        await desk.dictate()
        await wait { cleaning && !desk.controller.isRecording }
        let started = Date()
        desk.controller.cancel()
        let isSaid: Bool
        if case .notice = desk.controller.phase { isSaid = true } else { isSaid = false }
        await desk.settle()
        check("Escape during cleanup stops it", Date().timeIntervalSince(started) < 2 && isSaid && desk.pasted.isEmpty && desk.clipboard.isEmpty, "\(desk.pasted.count) pasted")
        check("the heard text stays in History, also of one that was waiting",
            desk.store.items.map(\.deliveredText) == ["and this one", "um keep this one"]
                && desk.store.items.allSatisfy { $0.status == .done && $0.cleanText == nil && !$0.pasted }, "\(desk.store.items.map(\.status))")
        check("Escape is only taken while it means something", escape == [true, false], "\(escape)")
        await desk.dictate()
        await desk.settle()
        check("the next dictation is not stopped", desk.pasted.map(\.text) == ["the next one"], "")

        // While the text waits for the trigger.
        desk.hears(["held back"])
        desk.pasted = []
        await desk.dictate()
        await pause(0.05)
        desk.controller.hotkeyDown()
        await pause(0.5)
        desk.controller.cancel()
        let still = desk.controller.isRecording
        desk.controller.cancel()
        desk.controller.hotkeyUp()
        await desk.settle()
        check("Escape goes to the recording first, then to the text that waits", !still && desk.pasted.isEmpty && desk.store.items.count == 5, "\(desk.store.items.count)")
    }

    private static func quitting(_ model: AppModel, _ check: SafetyTests.Check) async {
        let url = Paths.root.appendingPathComponent("quit.sqlite")
        guard let desk = try? Desk(model, database: url) else { return check("a dictation desk", false, "") }
        desk.controller.chain.steps[.hear] = { draft, _ in
            var draft = draft
            HearStep.take(swapped(), into: &draft)
            return draft
        }
        var isCleaning = false
        desk.controller.chain.steps[.cleanup] = { draft, _ in
            isCleaning = true
            await pause(60)
            return draft
        }
        await desk.dictate()
        await pause(0.25)
        await desk.dictate()
        await wait { isCleaning && !desk.controller.isRecording }
        let left = desk.store.items.map(\.status)
        // Quit here: another launch opens what is on disk.
        guard let next = try? Desk(model, database: url) else { return check("the database opens again", false, "") }
        next.hears(["from the recording"])
        next.controller.chain.steps[.cleanup] = { draft, _ in draft }
        await next.controller.recoverUnfinished()
        check("quitting in the middle loses neither dictation",
            left == [.transcribing, .cleaning] && next.store.items.map(\.rawText) == ["from the recording", "ship the keti build tonight"]
                && next.store.items.allSatisfy { $0.status == .done && $0.recovered }, "\(left), \(next.store.items.map(\.status))")
        check("a recovered one keeps its swap, and nothing is pasted",
            next.store.items.last?.cleanText == "ship the Kedi build tonight" && next.pasted.isEmpty, "")
        desk.controller.cancel()
        await desk.settle()
    }

    // MARK: Numbers

    private static func numbers(_ model: AppModel, _ check: SafetyTests.Check) async {
        let url = Paths.root.appendingPathComponent("numbers.sqlite")
        guard let desk = try? Desk(model, database: url) else { return check("a dictation desk", false, "") }
        let store = desk.store
        model.settings.cleanupEnabled = false
        store.saveTerms([VocabularyTerm(text: "Kedi", aliases: ["keti"], source: .manual, fixCase: true)])
        desk.hears(["ship the keti build", "one more"])
        await desk.dictate()
        await desk.settle()
        guard let id = store.items.first?.id else { return check("a dictation to count", false, "") }
        // What 0.3.0 did: the Directory, and nothing else while cleanup is off.
        check("with everything off a dictation comes out as in 0.3.0", desk.pasted.map(\.text) == [VocabularyText.apply(store.terms, to: "ship the keti build")], "")
        let run = store.runs[id]
        check("each step is timed", Set(run?.ms?.keys.map { $0 } ?? []).isSuperset(of: ["queue", "hear", "directory", "cleanup", "deliver", "total"]), "\(run?.ms ?? [:])")
        check("the result of cleanup is kept", run?.cleanup == "off" && (run?.seconds ?? 0) > 0.3, run?.cleanup ?? "none")
        let raw = (try? JSONEncoder().encode(run)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        check("the numbers have no words in them", !raw.isEmpty && !["kedi", "keti", "ship", "build"].contains { raw.lowercased().contains($0) }, "")

        func rows(_ store: Store) -> Int64 { (try? store.db.scalarInt("SELECT COUNT(*) FROM dictation_side")) ?? -1 }
        store.updateRun(id) { $0.edited = true }
        store.update(id) { $0.pasted = false }
        try? store.reload()
        check("they outlast a restart and a change to the dictation", store.runs[id]?.edited == true && store.runs[id]?.ms == run?.ms, "")
        let snapshot = Paths.root.appendingPathComponent("numbers-backup.sqlite")
        try? store.snapshot(to: snapshot)
        store.delete(id)
        check("they go with the dictation", store.runs[id] == nil && rows(store) == 0, "\(rows(store))")
        try? store.restore(from: snapshot)
        check("a backup brings them back", store.runs[id]?.edited == true, "")

        // The statements 0.3.0 uses on the same file.
        let old = try? SQLiteDB(path: url.path)
        let columns = "id, created_at, duration, status, raw_enc, clean_enc, word_count, target_app, stt_model, llm_model, audio_file, recovered, pasted, error"
        let read = try? old?.query("SELECT \(columns) FROM dictation ORDER BY created_at DESC") { $0.text(0) }
        try? old?.run("INSERT OR REPLACE INTO dictation (\(columns)) SELECT \(columns) FROM dictation")
        let kept = rows(store)
        try? old?.run("DELETE FROM dictation WHERE id = ?", [.text(id)])
        check("0.3.0 can still open, save and delete", read == [id] && kept == 1 && rows(store) == 0, "\(kept), \(rows(store))")
        old?.close()
        try? store.restore(from: snapshot)
        store.deleteAll()
        // It takes the folder for meeting audio along, which later checks need.
        try? Paths.ensure()
        check("Delete Everything takes the numbers too", rows(store) == 0 && store.runs.isEmpty, "")

        let later = Data(#"{"cleanup":"somethingNew","ms":{"hear":12,"unknown":3},"mood":5}"#.utf8)
        check("numbers from a later version still load", (try? JSONDecoder().decode(DictationRun.self, from: later))?.ms?["hear"] == 12, "")
        try? store.restore(from: snapshot)
        _ = try? store.db.exec("DROP TABLE dictation_side")
        try? store.snapshot(to: Paths.root.appendingPathComponent("from-3.sqlite"))
        let from3 = try? Store(vault: model.vault, url: Paths.root.appendingPathComponent("from-3.sqlite"))
        check("a history from 0.3.0 opens", from3?.items.map(\.id) == [id] && from3?.runs.isEmpty == true, "")
    }

    // MARK: Context, features, settings

    private static func context(_ check: SafetyTests.Check) async {
        let slow: ContextReader.Source = { _, reading in
            Thread.sleep(forTimeInterval: 1.5)
            reading.update { $0.windowTitle = "too late" }
        }
        let quick: ContextReader.Source = { _, reading in reading.update { $0.project = "greenhouse" } }
        let start = DictationContext(appName: "Mail", bundleID: "com.apple.mail", appKind: AppKind(bundleID: "com.apple.mail"))
        let began = Date()
        let reading = ContextReader.read(start, app: 1, sources: [slow, quick])
        let returned = Date().timeIntervalSince(began)
        let found = await reading.value()
        let waited = Date().timeIntervalSince(began)
        check("key down does not wait for the context", returned < 0.1, String(format: "%.3f s", returned))
        check("nothing waits longer for it than the budget", waited < 0.8 && found.project == "greenhouse" && found.windowTitle == nil, String(format: "%.2f s", waited))
        check("apps are sorted by what they are for",
            found.appKind == .mail && AppKind(bundleID: "com.apple.Terminal") == .terminal && AppKind(bundleID: "com.example.mail") == .other
                && AppKind(bundleID: "com.jetbrains.pycharm") == .code, "")
    }

    private static func seams(_ model: AppModel, _ check: SafetyTests.Check) {
        let ids = Feature.all.map(\.id)
        check("every feature has an id of its own and says what it does",
            Set(ids).count == ids.count && Feature.all.allSatisfy { !$0.id.isEmpty && !$0.title.isEmpty && !$0.line.isEmpty }, "\(ids.count) features")
        let settings = model.settings
        let one = Feature(id: "test.one", title: "One", line: "For the self test", group: .screens, isOnByDefault: true)
        let two = Feature(id: "test.two", title: "Two", line: "For the self test", group: .screens)
        let before = (settings.isOn(one), settings.isOn(two), settings.verdict(one))
        var changes = 0
        let watch = settings.objectWillChange.sink { changes += 1 }
        settings.binding(for: one).wrappedValue = false
        settings.setOn(two, true)
        settings.setVerdict(one, .drop)
        settings.values = [:]
        check("features remember their switch and the verdict",
            before == (true, false, .none) && !settings.isOn(one) && settings.isOn(two) && settings.verdict(one) == .drop && settings.verdict(two) == .none, "")
        struct Pair: Codable, Equatable { var a = 1; var b = ["x"] }
        let key = SettingKey("test.pair", Pair())
        settings[key].b.append("y")
        settings.values = [:]
        check("a lane's own settings are saved and published", settings[key] == Pair(a: 1, b: ["x", "y"]) && changes == 4, "\(changes) changes")
        settings.values = [:]
        check("a value that no longer decodes reads as the default", settings[SettingKey("test.pair", 7)] == 7, "")
        settings.values = [:]
        settings.reset(key)
        check("a setting goes back to its default", settings[key] == Pair(), "")
        watch.cancel()
    }

    private static func refusals(_ check: SafetyTests.Check) {
        let raw = "um so i think we should uh ship it on friday"
        func reason(_ output: String, _ raw: String) -> CleanupRefusal? {
            if case .failure(let why) = Cleaner.check(output, raw: raw) { return why }
            return nil
        }
        check("a refused cleanup says why",
            reason(String(repeating: "Shipping on Friday is a great idea because ", count: 6), raw) == .length
                && reason("This is slow.", "this is fucking slow") == .swearing && reason("Sure, I think we should ship it on Friday.", raw) == .chatter
                && reason(" ", raw) == .empty && reason("I think we should ship it on Friday.", raw) == nil, "")
        check("the prompt is the one of 0.3.0",
            Cleaner.message(for: CleanupRequest(text: "hello there", glossary: ["Kedi", "Plaid"]))
                == "<dictionary>\nKedi\nPlaid\n</dictionary>\n<transcript>\nhello there\n</transcript>", "")
    }
}
