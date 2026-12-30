import AppKit
import SwiftUI

/// `--selftest --only screens`. Needs nothing from other sections, and leaves
/// the settings and the store as it found them.
@MainActor
enum ScreensTests {
    typealias Check = SafetyTests.Check
    typealias Random = SearchSample.Random

    static func run(_ model: AppModel, check: Check) async {
        let settings = model.settings
        let on = Feature.all.filter(settings.isOn)
        let saved = (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled, settings.audioRetention)
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = (false, false, false, false, false)
        defer {
            (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled, settings.audioRetention) = saved
            Feature.all.forEach { settings.setOn($0, on.contains($0)) }
            settings[.trials] = []
            settings.reset(.startSound)
            settings.onChange = { [weak trials = model.trials] in trials?.follow($0) }
            settings.reset(.keepRecordings)
            OutputService.outlet = OutputService.system
        }
        home(check)
        sidebar(model, check)
        review(settings, check)
        claims(settings, check)
        rule(check)
        await chance(check)
        await trials(model, check)
        fates(check)
        await drawing(model, check)
        await outcomesKept(model, check)
        await another(model, check)
        await outcomes(model, check)
        await texts(model, check)
        await recordings(model, check)
        await readOnly(model, check)
        menus(model, check)
        blind(model, check)
        await history(model, check)
        settingsScreen(settings, check)
        await backups(model, check)
        await look(model, check)
    }

    // MARK: Which is better?

    private static func blind(_ model: AppModel, _ check: Check) {
        check("47 choices settle 70 to 30, and not 68 to 32",
            BlindRule.decide(a: 33, b: 14) == .won(.a) && BlindRule.decide(a: 15, b: 32) == nil && BlindRule.decide(a: 14, b: 33) == .won(.b), "")
        check("nobody looks between 47, 85 and 194", BlindRule.decide(a: 46, b: 0) == nil && BlindRule.decide(a: 60, b: 0) == nil && BlindRule.next(after: 47) == 85, "")
        check("at 194 without a winner it ends", BlindRule.decide(a: 100, b: 94) == .same && BlindRule.decide(a: 117, b: 77) == .won(.a), "")
        check("the chance of a split is worked out exactly", abs(BlindRule.chance(1, of: 1) - 0.5) < 1e-9 && abs(BlindRule.chance(8, of: 10) - 56.0 / 1_024) < 1e-9, "")

        var random = Random(state: 11)
        func run(_ share: Double) -> TrialOutcome {
            var (a, b) = (0, 0)
            while true {
                if random.unit() < share { a += 1 } else { b += 1 }
                if let outcome = BlindRule.decide(a: a, b: b) { return outcome }
            }
        }
        let even = (0..<3_000).filter { _ in run(0.5) != .same }.count
        check("no real preference names no winner: 3,000 made-up sittings", even < 150, String(format: "a winner in %.1f%%", Double(even) / 30))
        let clear = (0..<3_000).filter { _ in run(0.7) == .won(.a) }.count
        check("a 70 to 30 preference is found", clear > 2_850, String(format: "found in %.1f%%", Double(clear) / 30))

        check("the same text twice is not a pair", BlindChoices.pair("x", a: "same", b: "same", leftIs: .a) == nil, "")
        let pairs = (0..<12).compactMap { BlindChoices.pair("d\($0)", a: "tidy \($0)", b: "rewrite \($0)", leftIs: $0 % 2 == 0 ? .a : .b) }
        var generator = Random(state: 3)
        let sitting = BlindChoices.sitting(pairs, using: &generator)
        let again = sitting.last
        let first = sitting.first { $0.itemID == again?.itemID }
        check("a sitting is nine pairs and one of them again with its sides swapped",
            sitting.count == 10 && again?.isRepeat == true && first?.left == again?.right && first?.leftIs == again?.leftIs.other, "")
        check("the sides are shuffled", Set(pairs.map(\.leftIs)).count == 2 && pairs[0].left == "tidy 0" && pairs[1].left == "rewrite 1", "")

        let settings = model.settings
        settings[.blind] = []
        let choices = BlindChoices(store: model.store, settings: settings, controller: model.controller)
        choices.ask("style")
        choices.begin(pairs)
        // Always the Tidy text, wherever it stands.
        while let pair = choices.current { choices.choose(pair.leftIs == .a ? .left : .right) }
        let count = choices.count("style")
        check("a pick counts for the way it was, not for the side it stood on", count.a == 9 && count.b == 0 && count.repeats == 1 && count.agreed == 1, "\(count.a) \(count.b)")
        check("only counts and ids are kept about the choices",
            (try? JSONEncoder().encode(settings[.blind])).flatMap { String(data: $0, encoding: .utf8) }.map { !$0.contains("tidy") && !$0.contains("rewrite") } == true
                && count.seen.count == 9, "")
        check("how it stands is said without naming a side", choices.standing(.style) == "9 of 47 picks" && choices.isOver, choices.standing(.style))
        check("a marked text shows the words the other one lacks", BlindSheet.marked("a b c", against: "a x c").runs.contains { $0.underlineStyle != nil }, "")
        settings[.blind] = []
    }

    // MARK: History

    private static func history(_ model: AppModel, _ check: Check) async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_798_300_000)
        func made(_ id: String, hoursAgo: Double) -> Dictation { Dictation(id: id, createdAt: now.addingTimeInterval(-hoursAgo * 3_600)) }
        let days = HistoryDay.group([made("a", hoursAgo: 1), made("b", hoursAgo: 2), made("c", hoursAgo: 26), made("d", hoursAgo: 80), made("e", hoursAgo: 9_000)], now: now, calendar: calendar)
        check("dictations stand under Today, Yesterday and then the date",
            days.map(\.title).prefix(2) == ["Today", "Yesterday"] && days.map { $0.items.count } == [2, 1, 1, 1] && days.count == 4
                && !days[2].title.contains("202") && days[3].title.contains("202"), days.map(\.title).joined(separator: " / "))

        guard let desk = try? DictationTests.Desk(model) else { return check("a desk for History", false, "") }
        desk.hears(["the first of two", "the second of two"])
        for _ in 0..<2 {
            await desk.dictate()
            await desk.settle()
        }
        let (newest, older) = (desk.store.items[0], desk.store.items[1])
        let pending = PendingDelete()
        pending.delete(newest, in: desk.store)
        let hidden = pending.ids == [newest.id] && desk.store.item(newest.id) != nil
        pending.undo()
        check("Delete can be taken back: nothing is gone until the moment is over", hidden && pending.items.isEmpty && desk.store.items.count == 2, "")
        // T33: a second delete does not make the first one final, and each comes back, the last one first.
        pending.delete(newest, in: desk.store)
        pending.delete(older, in: desk.store)
        let bothWait = desk.store.items.count == 2 && pending.ids == [newest.id, older.id] && pending.line?.contains("2 dictations") == true
        let first = pending.undo()?.id
        let second = pending.undo()?.id
        check("several deletes wait side by side, and Undo takes them back one by one",
            bothWait && first == older.id && second == newest.id && pending.undo() == nil && desk.store.items.count == 2, pending.line ?? "")
        pending.delete(newest, in: desk.store, after: 0.05)
        pending.delete(older, in: desk.store, after: 30)
        await DictationTests.wait(2) { desk.store.item(newest.id) == nil }
        check("each has its own moment: when it is over that one is gone for good, the other still waits",
            desk.store.item(newest.id) == nil && desk.store.item(older.id) != nil && pending.ids == [older.id], "")
        pending.finish()
        check("quitting finishes a delete that was waiting", desk.store.items.isEmpty && pending.items.isEmpty, "")

        // T28: the selection is the owner's. Only a new question moves it.
        let listed = ["a", "b", "c", "d"]
        check("a changed history leaves the selected match alone, a new question selects the best one",
            HistoryChoice.settle("c", in: listed) == "c" && HistoryChoice.settle("c", in: listed, newQuestion: true) == "a"
                && HistoryChoice.settle("x", in: listed) == "a" && HistoryChoice.settle(nil, in: []) == nil, "")
        check("Return, Delete and Command-C act only on a row that is in the list",
            HistoryChoice.chosen("c", in: listed) == "c" && HistoryChoice.chosen("x", in: listed) == nil && HistoryChoice.chosen(nil, in: listed) == nil, "")
        check("after a delete the next row is selected, or the last",
            HistoryChoice.neighbour(of: "b", in: listed) == "c" && HistoryChoice.neighbour(of: "d", in: listed) == "c" && HistoryChoice.neighbour(of: "a", in: ["a"]) == nil, "")
        // T38: while something is typed, Command-Z belongs to that text.
        check("with the keyboard in a text, Command-Z is that text\u{2019}s",
            HistoryChoice.isTyping(NSTextView()) && !HistoryChoice.isTyping(NSTableView()) && !HistoryChoice.isTyping(nil), "")

        func task(_ text: String, _ origin: PersonPage.Task.Origin, meeting: String = "m") -> PersonPage.Task {
            PersonPage.Task(id: text, text: text, who: "Me", origin: origin, date: now, title: "Pricing", meetingID: meeting)
        }
        let once = HomeNow.once([
            task("Great. I need to redo the pricing page before then", .words), task("redo the pricing page before the beta", .notes),
            task("I will call the printer", .words), task("redo the pricing page before the beta", .notes, meeting: "other"),
        ])
        check("something promised and noted is on Home once, the way the notes put it",
            once.map(\.text) == ["redo the pricing page before the beta", "I will call the printer", "redo the pricing page before the beta"], "\(once.count)")
        let samples = (0..<16_000).map { Float(sin(Double($0) * 0.2)) * 0.2 }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Paths.root.path))?.count
        let wave = RecordingPlayer.wave(samples)
        let player = RecordingPlayer.player(for: samples)
        check("a recording plays from memory: one second of sound is one second to play",
            wave.count == 44 + 32_000 && player.map { abs($0.duration - 1) < 0.01 && $0.url == nil } == true, "\(player?.duration ?? 0)")
        check("and nothing is written to disk for it", (try? FileManager.default.contentsOfDirectory(atPath: Paths.root.path))?.count == files, "")

        var corrected = Dictation(id: "x", createdAt: now)
        (corrected.rawText, corrected.sentText, corrected.cleanText) = ("ship the keti build", "Ship the Keti build.", "Ship the Kedi build.")
        let json = (try? PrivacySection.exported([corrected], json: true)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let markdown = (try? PrivacySection.exported([corrected], json: false)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        check("an export has all three texts", json.contains("\"delivered\" : \"Ship the Keti build.\"") && json.contains("Kedi") && json.contains("keti build\"")
            && markdown.contains("**Delivered:** Ship the Keti build."), "")
        // T39: corrected back to exactly what was heard. Cleanup did the damage, and that has to show.
        var back = Dictation(id: "y", createdAt: now)
        (back.rawText, back.sentText, back.cleanText) = ("ship the build", "Ship the bill.", nil)
        let backMarkdown = (try? PrivacySection.exported([back], json: false)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        var plain = Dictation(id: "z", createdAt: now)
        plain.rawText = "ship the build"
        check("a correction back to what was heard does not call the heard text delivered, and shows what changed",
            !ThreeTexts.heardWasDelivered(back) && ThreeTexts.hasChanges(back) && ThreeTexts.delivered(back) == "Ship the bill."
                && ThreeTexts.heardCaption(back) == nil && ThreeTexts.heardWasDelivered(plain) && !ThreeTexts.hasChanges(plain)
                && ThreeTexts.heardCaption(plain) == "Delivered as heard", "")
        check("and its export has the delivered text too", backMarkdown.contains("**Delivered:** Ship the bill.") && backMarkdown.contains("**Original:** ship the build"), backMarkdown)
        let unsure = UnsureWord.find(in: "ship the  keti build\ntonight", sure: [98, 99, 31, 90, 49])
        let dotted = UnsureWord.marked("ship the  keti build\ntonight", unsure)
        check("a word the speech model doubted is found, and only with a number for every word",
            unsure.map(\.word) == ["keti", "tonight"] && UnsureWord.find(in: "ship the keti", sure: [98, 99]).isEmpty && UnsureWord.find(in: "ship", sure: nil).isEmpty, "")
        check("it gets a dotted line and can be clicked, and the text stays letter for letter",
            String(dotted.characters) == "ship the  keti build\ntonight" && dotted.runs.filter { $0.link != nil }.map { String(dotted[$0.range].characters) } == ["keti", "tonight"], "")
        let directory = [VocabularyTerm(text: "Kedi", aliases: ["keddy"], fixCase: true), VocabularyTerm(text: "Proxmox", fixCase: true)]
        check("the Directory's nearest word is suggested, and nothing for a word it already knows",
            UnsureWord.suggestion(for: "keti", in: directory)?.text == "Kedi" && UnsureWord.suggestion(for: "keddy", in: directory) == nil
                && UnsureWord.suggestion(for: "tonight", in: directory) == nil && UnsureWord.suggestion(for: "Kedi", in: directory) == nil, "")
        let marked = ChangeBlock.marked(from: "ship the keti build", to: "ship the Kedi build")
        check("what changed is marked word by word, not by colour alone",
            marked.runs.contains { $0.strikethroughStyle != nil } && marked.runs.contains { $0.underlineStyle != nil } && String(marked.characters).contains("keti Kedi"), "")
    }

    // MARK: Settings

    private static func settingsScreen(_ settings: AppSettings, _ check: Check) {
        let names = SettingsEntry.all.map(\.name)
        check("every setting that can be found has its own name", Set(names).count == names.count, "")
        check("typing a word finds the setting", SettingsEntry.search("sound").map(\.name) == ["sounds"] && SettingsEntry.search("7 days").map(\.name) == ["keep"]
            && SettingsEntry.search("zzz").isEmpty && SettingsEntry.search("").isEmpty, SettingsEntry.search("sound").map(\.name).joined(separator: " "))
        // 4.2: most switches have no row in Settings. Search finds the switch itself.
        let hidden = Feature.all.filter { !SettingsEntry.switches($0.title).contains($0) }.map(\.title)
        check("Settings search finds every switch by its title", hidden.isEmpty && Feature.all.count > 40, hidden.prefix(5).joined(separator: " / "))
        check("typing home finds the numbers on Home, and nothing is found for nothing",
            SettingsEntry.switches("home").contains(.homeNumbers) && SettingsEntry.switches("numbers hom") == [.homeNumbers] && SettingsEntry.switches("zzz").isEmpty && SettingsEntry.switches(" ").isEmpty,
            SettingsEntry.switches("home").map(\.title).joined(separator: " / "))
        check("the setting that starts captions with Sotto is found by its own words",
            SettingsEntry.search("start captions").map(\.name) == ["captions"] && SettingsEntry.search("captions microphone").map(\.name).contains("captions"), SettingsEntry.search("start captions").map(\.name).joined(separator: " "))
        // V82: a word that found a setting in 4.0 still finds one, whatever the row is called now.
        let unfound = Self.searchWordsOf4.split(separator: " ").map(String.init).filter { SettingsEntry.search($0).isEmpty }
        check("every word Settings search knew in 4.0 still finds a setting", unfound.isEmpty, unfound.joined(separator: " "))
        check("the lines about Home and Settings say what is there now",
            Feature.settingsGroups.line.hasPrefix("Nine groups") == (SettingsGroup.allCases.count == 9) && Feature.newHome.line.contains("Quiet Home is off"), Feature.settingsGroups.line)
        // A link names a row, or a whole group ("settings:about").
        let lost = Feature.all.compactMap(\.opens).filter { $0.hasPrefix("settings:") }.map { String($0.dropFirst(9)) }
            .filter { !names.contains($0) && SettingsGroup(rawValue: $0) == nil }
        check("every link into Settings names a row or a group that is there", lost.isEmpty && SettingsGroup(rawValue: "about") == .about, lost.joined(separator: " "))
        // The app's own number and the one on screen are the same version.
        let info = Bundle.main.infoDictionary ?? [:]
        check("this is 0.4.2, build 9, and the screens call it 4.2",
            info["CFBundleShortVersionString"] as? String == "0.4.2" && info["CFBundleVersion"] as? String == "9"
                && Review.plain(info["CFBundleShortVersionString"] as? String ?? "") == Review.version, "\(info["CFBundleShortVersionString"] ?? "") (\(info["CFBundleVersion"] ?? ""))")
        check("an older version is written the same way wherever it is named",
            Review.plain("0.4.0") == "4.0" && Review.plain("0.3.0") == "3.0" && OnlyOne.Other(pid: 1, version: "0.4.0").name == "Sotto 4.0"
                && BackupService.before4.shown == "4.0" && BackupService.before4.shownBack == "3.0"
                && ![Store.noCopy, Store.neverCopied, BackupService.voiceStays, SettingsHelp.before4].contains { $0.contains("0.") }, "")
        check("What's new opens by itself once for a version, also after 4.0 was opened in between",
            Review.opensItself("4.1", seen: []) && !Review.opensItself("4.1", seen: ["4.1"]) && Review.opensItself("4.2", seen: ["4.1"]), "")
        // 4.0 had a switch for sounds and a set that could be None.
        let (sounds, set, pillSounds) = (settings.playSounds, settings[.soundSet], settings.isOn(.pillSounds))
        settings.setOn(.pillSounds, true)
        (settings.playSounds, settings[.soundSet]) = (true, .none)
        let none = settings.soundsOn
        settings[.soundSet] = .classic
        let classic = settings.soundsOn
        settings.playSounds = false
        let off = settings.soundsOn
        settings.setOn(.pillSounds, false)
        (settings.playSounds, settings[.soundSet]) = (true, .none)
        let before = settings.soundsOn
        check("sounds are off for dictations and meetings alike when the set is None, and on as in 3.0 without the sets", !none && classic && !off && before, "\(none) \(classic) \(off) \(before)")
        (settings.playSounds, settings[.soundSet]) = (sounds, set)
        settings.setOn(.pillSounds, pillSounds)
        // What is read in other apps, and what is kept of it.
        let (context, learn, edit) = (settings.isOn(.cursorContext), settings.isOn(.cursorLearn), settings.isOn(.editByVoice))
        func footer(_ context: Bool, _ learn: Bool, _ edit: Bool) -> String {
            settings.setOn(.cursorContext, context)
            settings.setOn(.cursorLearn, learn)
            settings.setOn(.editByVoice, edit)
            return OutputSection.footer(settings) ?? ""
        }
        check("Pasting says what is kept of what Sotto reads: the words you fix, and text replaced by voice",
            footer(true, true, false).contains("Only the words you fix are saved") && !footer(true, true, true).contains("Nothing it reads is saved")
                && footer(true, true, true).contains("kept in History") && footer(true, false, false).contains("Nothing it reads is saved") && footer(false, false, false).isEmpty, footer(true, true, true))
        settings.setOn(.cursorContext, context)
        settings.setOn(.cursorLearn, learn)
        settings.setOn(.editByVoice, edit)
        check("the help in Settings is under 200 words", SettingsHelp.words < 200, "\(SettingsHelp.words) words")
        check("each help text is one short sentence", SettingsHelp.shown.allSatisfy { $0.wordCount <= 20 }, "")
    }

    // MARK: Backups

    private static func backups(_ model: AppModel, _ check: Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a desk for backups", false, "") }
        let settings = model.settings
        settings.setOn(.quietBackups, true)
        let service = BackupService(store: desk.store, settings: settings)
        desk.hears(["keep this one please"])
        await desk.dictate()
        await desk.settle()
        let url = await service.backUp()
        check("a backup written in the background can be read",
            url.flatMap { try? desk.store.validateSnapshot($0) } == 1 && !service.isRunning && service.lastError == nil, service.lastError ?? "")

        // Recorded after the snapshot and cancelled: the sound is all there is of it.
        desk.controller.hotkeyDown()
        await DictationTests.pause(0.5)
        desk.controller.cancel()
        desk.controller.triggerReleased()
        let cancelled = desk.store.items.first
        let file = cancelled?.audioFile.map { Paths.audioFile($0).path } ?? ""
        guard let url, cancelled?.status == .failed, FileManager.default.fileExists(atPath: file) else { return check("a cancelled recording keeps its sound", false, "") }
        // T36: a recording from 12 days ago, as with "Keep for 30 days".
        let old = Date().addingTimeInterval(-12 * 86_400)
        if let cancelled { desk.store.update(cancelled.id) { $0.createdAt = old } }
        try? FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file)
        let kept = try? service.restore(url)
        desk.controller.sweepAudio()
        let back = cancelled.flatMap { desk.store.item($0.id) }
        check("a restore keeps a recording made after the snapshot, also one 12 days old, and the sweep leaves its sound alone",
            kept == 1 && back?.status == .failed && back?.error == BackupService.afterSnapshot && back?.rawText == ""
                && FileManager.default.fileExists(atPath: file) && desk.store.items.count == 2, "\(kept ?? -1)")
        settings.setOn(.quietBackups, false)
        let plain = await service.backUp()
        check("with the switch off a backup is made as in 3.0", plain != nil, "")
        settings.setOn(.quietBackups, true)
        service.deleteAll()
    }

    // MARK: Look

    /// The colour of the words and of what is behind them, read from a render.
    private static func measure(_ view: some View, dark: Bool) async -> Double {
        let size = NSSize(width: 220, height: 100)
        let shown = AnyView(view.frame(width: size.width, height: size.height).ignoresSafeArea().environment(\.colorScheme, dark ? .dark : .light))
        let window = SelfTest.stage(shown, size: size, dark: dark)
        defer { window.orderOut(nil) }
        await DictationTests.pause(0.15)
        guard let host = window.contentView, let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return 0 }
        host.cacheDisplay(in: host.bounds, to: image)
        // How light each dot is. Every second one is enough: the strokes of these letters are wider.
        var lights: [Double] = []
        for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: image.pixelsWide, by: 2) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.99 else { continue }
                func channel(_ value: CGFloat) -> Double {
                    let value = Double(value)
                    return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                lights.append(0.2126 * channel(color.redComponent) + 0.7152 * channel(color.greenComponent) + 0.0722 * channel(color.blueComponent))
            }
        }
        // What is behind the words is what there is most of.
        var counts: [Int: Int] = [:]
        for light in lights { counts[Int(light * 1_000), default: 0] += 1 }
        guard let most = counts.max(by: { $0.value < $1.value })?.key else { return 0 }
        let behind = Double(most) / 1_000
        return lights.reduce(1.0) { max($0, (max($1, behind) + 0.05) / (min($1, behind) + 0.05)) }
    }

    private static func look(_ model: AppModel, _ check: Check) async {
        let settings = model.settings
        // Large and heavy, so that the middle of a stroke has the colour itself and not a blend with what is behind it.
        let word = Text("Wm 12").font(.system(size: 44, weight: .heavy))
        let window = Color(nsColor: .windowBackgroundColor)
        func card(_ content: some View) -> some View {
            ZStack {
                Rectangle().fill(.background.secondary)
                content
            }
        }
        func faintest(strong: Bool) async -> (ratio: Double, name: String) {
            settings.setOn(.strongColors, strong)
            Theme.isStrong = strong
            var worst = (ratio: Double.infinity, name: "")
            for dark in [false, true] {
                let cases: [(String, AnyView)] = [
                    ("a caption", AnyView(ZStack { Rectangle().fill(window); word.foregroundStyle(Theme.quiet) })),
                    ("a caption on a card", AnyView(card(word.foregroundStyle(Theme.quiet)))),
                    ("a name in the accent colour", AnyView(card(word.foregroundStyle(Theme.accentText)))),
                    ("the word Recording", AnyView(card(word.foregroundStyle(Theme.recordingText)))),
                    ("a word put in", AnyView(card(word.foregroundStyle(Theme.success)))),
                    ("a warning", AnyView(card(word.foregroundStyle(Theme.warning)))),
                    ("the words on a button", AnyView(ZStack { Rectangle().fill(Theme.accent); word.foregroundStyle(.white) })),
                ]
                for (name, view) in cases {
                    let ratio = await measure(view, dark: dark)
                    if CommandLine.arguments.contains("--spoken") { print(String(format: "contrast %@ %@ %@: %.2f", strong ? "new" : "old", dark ? "dark" : "light", name, ratio)) }
                    if ratio < worst.ratio { worst = (ratio, "\(name), \(dark ? "dark" : "light")") }
                }
            }
            return worst
        }
        let old = await faintest(strong: false)
        let new = await faintest(strong: true)
        check("text in the app's own colours stands out at least 4.5 to 1, measured from renders in light and dark",
            new.ratio >= 4.5, String(format: "faintest %.2f to 1 (%@), was %.2f to 1 (%@)", new.ratio, new.name, old.ratio, old.name))
        check("with the switch off the colours are those of 3.0", old.ratio < 3, String(format: "%.2f", old.ratio))

        // The longest group of Settings, measured from a tall render: where the last row ends.
        let navigation = DashboardWindow.shared.navigation
        var tallest = (height: 0.0, name: "")
        var heights: [String] = []
        for group in SettingsGroup.allCases {
            navigation.settingsTarget = group.rawValue
            let size = NSSize(width: 780, height: 1_400)
            let window = SelfTest.stage(AnyView(DashboardWindow.shared.makeRootView(tab: .settings)), size: size)
            await DictationTests.pause(0.5)
            if let host = window.contentView, let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: image)
                let scale = Double(image.pixelsHigh) / size.height
                // Right of the sidebar, from the bottom up: the first row that is not empty window.
                let columns = stride(from: Int(260 * scale), to: image.pixelsWide - 4, by: max(1, Int(6 * scale)))
                let empty = image.colorAt(x: image.pixelsWide - 3, y: image.pixelsHigh - 3)
                var last = 0
                for y in stride(from: image.pixelsHigh - 1, through: 0, by: -1) where columns.contains(where: { image.colorAt(x: $0, y: y) != empty }) {
                    last = y
                    break
                }
                // Less the toolbar, which a render leaves empty.
                let height = Double(last) / scale - 52
                heights.append("\(group.title) \(Int(height))")
                if height > tallest.height { tallest = (height, group.title) }
            }
            window.orderOut(nil)
        }
        navigation.settingsTarget = nil
        check("the longest group of Settings is under 700 points", tallest.height > 100 && tallest.height < 700, heights.joined(separator: ", "))

        // What VoiceOver reads on every tab, with the practice data in it: no thing has two names.
        PracticeData.fill(model)
        let retired = ["Polish", "polish", "Dictionary", "dictionary", "Start Meeting", "Also heard as", "Original", "auto-paste", "Auto-paste",
            // 4.1: Test, Backup, To do, Speaker, Identify Again, Recording kept, Privacy, Try Again, Skipped, Fix.
            "Trial", "trial", "Snapshot", "snapshot", "Action Items", "Action items", "action items", "Tell Apart", "Voices", "audio saved", "Privacy and Backups",
            "Word Listening", "word listening", "Retry", "Refused", "refused", "Correct\u{2026}",
            // 4.2: the fourth number on Home is Saved vs typing.
            "Time saved"]
        var found: [String] = []
        var words = 0
        for tab in DashboardTab.allCases {
            let window = SelfTest.stage(AnyView(DashboardWindow.shared.makeRootView(tab: tab)), size: NSSize(width: 940, height: 640))
            await DictationTests.pause(0.4)
            // Screens describe themselves only once somebody has asked the app the way VoiceOver does.
            var asked: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier), kAXWindowsAttribute as CFString, &asked)
            _ = PracticeDriver.spoken(in: window)
            await DictationTests.pause(0.3)
            let spoken = PracticeDriver.spoken(in: window)
            if CommandLine.arguments.contains("--spoken") { print("== \(tab.rawValue)\n\(spoken)") }
            words += spoken.wordCount
            if tab == .trials {
                // V79: what a test costs is said before Start.
                let unsaid = model.trials.catalogue.filter { model.trials.state($0.id) == nil }.compactMap(\.caution).filter { !spoken.contains($0) }
                check("a test that can be started says what it costs", unsaid.isEmpty && Trial.all.contains { $0.caution != nil }, unsaid.joined(separator: " / "))
            }
            if tab == .review {
                // Folded, the page is short. Opened, nothing is missing.
                let all = SelfTest.stage(AnyView(DashboardWindow.shared.environment(ReviewView(allOpen: true))), size: NSSize(width: 760, height: 640))
                await DictationTests.pause(0.4)
                _ = PracticeDriver.spoken(in: all)
                await DictationTests.pause(0.3)
                let opened = PracticeDriver.spoken(in: all)
                all.orderOut(nil)
                check("folded, What's New names the ten and the groups, not every switch",
                    Review.first.allSatisfy { spoken.contains($0.title) } && !spoken.contains(Feature.strongColors.title), "")
                let missing = Feature.all.filter { !opened.contains($0.title) }.map(\.id)
                check("every switch there is stands on the What's New page", missing.isEmpty && Feature.all.count > 40, "\(Feature.all.count) switches\(missing.isEmpty ? "" : ", not there: " + missing.prefix(5).joined(separator: " "))")
            }
            for word in retired where spoken.contains(word) {
                let line = spoken.split(separator: "\n").first { $0.contains(word) }.map(String.init) ?? ""
                found.append("\(tab.rawValue): \(line.trimmingCharacters(in: .whitespaces).prefix(70))")
            }
            window.orderOut(nil)
        }
        await homeRepairs(model, check)
        DashboardWindow.shared.navigation.tab = .home
        check("the screens can be read at all", words > 400, "\(words) words")
        check("no screen uses a retired word: one name per thing", found.isEmpty, found.prefix(4).joined(separator: " / "))
        model.store.meetings.forEach { model.store.deleteMeeting($0.id) }
        model.store.items.forEach { model.store.delete($0.id) }
        model.store.deleteTerms(Set(model.store.terms.map(\.id)))
        settings[.trials] = []
        model.trials.madeUp = [:]
    }

    /// 4.2: what Home hands to History, and what it does with a ticked task.
    private static func homeRepairs(_ model: AppModel, _ check: Check) async {
        let navigation = DashboardWindow.shared.navigation
        let done = model.store.items.filter { $0.status == .done && !$0.deliveredText.isEmpty && !$0.unreadable }
        // Not the newest, which History selects by itself.
        if let older = done.dropFirst(2).first, let newest = model.store.items.first {
            // The windows staged before this still follow the tab, so it stays on Home: this History is the only one.
            navigation.tab = .home
            navigation.historyChoice = older.id
            let window = SelfTest.stage(AnyView(DashboardWindow.shared.environment(NavigationStack { HistoryNow() })), size: NSSize(width: 940, height: 640))
            await DictationTests.pause(0.6)
            var asked: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier), kAXWindowsAttribute as CFString, &asked)
            _ = PracticeDriver.spoken(in: window)
            await DictationTests.pause(0.3)
            let spoken = PracticeDriver.spoken(in: window)
            func times(_ item: Dictation) -> Int { spoken.components(separatedBy: item.deliveredText).count - 1 }
            check("a click on Home's last dictation is taken by History and does not stay behind", navigation.historyChoice == nil, navigation.historyChoice ?? "")
            // Once in its row, once in the detail beside the list.
            check("and History shows that dictation, not the newest", times(older) > times(newest) && times(older) >= 2, "asked for \(times(older)), newest \(times(newest))")
            window.orderOut(nil)
        } else {
            check("the practice data has dictations to open from Home", false, "\(done.count)")
        }
        // Twelve to do, and the seven on Home are ticked one after the other.
        func task(_ id: Int, done: Bool = false) -> HomeTask { HomeTask(id: "t\(id)", text: "Task \(id)", isDone: done) }
        let all = (1...12).map { task($0) }
        var ticked: [HomeRows.Ticked] = []
        var worst = 7
        for _ in 1...7 {
            let rows = HomeRows.shown(open: all, ticked: ticked, most: 7)
            guard let next = rows.first(where: { !$0.isDone }), let place = rows.firstIndex(where: { $0.id == next.id }) else { break }
            ticked.append(HomeRows.Ticked(place: place, task: task(Int(next.id.dropFirst())!, done: true)))
            let after = HomeRows.shown(open: all, ticked: ticked, most: 7)
            worst = min(worst, after.filter { !$0.isDone }.count)
        }
        let after = HomeRows.shown(open: all, ticked: ticked, most: 7)
        let open = after.filter { !$0.isDone }.map(\.id)
        check("a ticked task never takes the place of an open one: after seven ticks of twelve the five that are left all show",
            ticked.count == 7 && open == ["t8", "t9", "t10", "t11", "t12"] && worst == 5 && after.count == 12, "\(open.joined(separator: " ")), fewest open in sight \(worst)")
        check("and the link counts what is open", HomeWords.link(open: 5, maybe: 0, most: 7).words == "Your page" && HomeWords.link(open: 11, maybe: 0, most: 7).words == "All 11", "")
        let one = HomeRows.shown(open: all, ticked: [HomeRows.Ticked(place: 2, task: task(3, done: true))], most: 7)
        check("a ticked row stays where it stood, so that the tick can be taken back",
            one.map(\.id) == ["t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8"] && one[2].isDone && HomeRows.stay >= 5 && HomeRows.stay <= 15, one.map(\.id).joined(separator: " "))
        let closed = navigation.closed
        DashboardWindow.shared.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        check("closing the window lets the ticked rows go", navigation.closed == closed + 1, "\(navigation.closed - closed)")
    }

    /// Every word of a title or of the hidden words in the Settings search of 4.0 (863500c).
    private static let searchWordsOf4 = """
        accessibility after again airpods aloud another app appears apps attendees audio automatically back backup best bigger boost bottom \
        calendar call cancel cancellation chat check classic claude cleanup clipboard code coding connected control copy corrected cursor custom \
        data days delay delete device dictate dictation dictations dictionary directory download during each echo edit encryption erase escape \
        events everything export features file files filler finder first fix flow folder folders forget free gemma grammar hands hears history \
        hold hotkey import indicator input json keep key keys language last launch learn left listen lists live llm login mac mail markdown \
        meeting microphone microphones model music name names never new note notes numbers obsidian off offer open option order output owner \
        panel parakeet password paste pasting pause per period pill place play player playing polish pop project prompt punctuation quality \
        quick quiet qwen read record recordings recovery remove replay repo reset restore retention review rewrite save send shortcut silent \
        size snapshot soft song sotto sound sounds speaker speakers speech spelling spotify start starts startup stop style summary switches \
        talk tap teach teams terminal tidy tink title top transcription trials twice undo use using vocabulary voice voices volume where \
        while who wispr words your zoom
        """

    // MARK: What's New

    /// The switches 4.0 shipped with (863500c). What is not among them came later and belongs in `Review.since4`.
    private static let switchesOf4 = """
        cleanup.apps cleanup.early cleanup.guard cleanup.habits cleanup.pieces cleanup.prompt cleanup.quick cleanup.takeBack cleanup.warm \
        cursor.context cursor.finish cursor.fit cursor.landing cursor.learn cursor.names cursor.sendWords cursor.shortcuts cursor.swap \
        hearing.early hearing.lastWord hearing.nameQuestions hearing.names hearing.shortStretches hearing.spokenForms hearing.ultra \
        notes.background notes.calm notes.catchUp notes.checked notes.dictated notes.edit notes.kinds notes.own notes.page notes.quiet \
        notes.title notes.whole personal.about personal.apps personal.directory personal.learning personal.listening personal.meetingNames \
        personal.notes personal.project personal.snippets personal.teach pill.arming pill.cancelCare pill.controls pill.earlySpeech \
        pill.editByVoice pill.endings pill.escapeStops pill.handsFreeAsks pill.liveWords pill.menu pill.micFollows pill.micOrder \
        pill.notHearing pill.quickNote pill.settles pill.shortSays pill.skipCleanup pill.sounds pill.speaks pill.stays screens.backups \
        screens.blind screens.colors screens.compare screens.history screens.home screens.keys screens.play screens.quality \
        screens.settings screens.threeTexts screens.trials screens.unsure
        """

    private static func review(_ settings: AppSettings, _ check: Check) {
        let all = Feature.all
        check("every switch has its own id, a title and one line", Set(all.map(\.id)).count == all.count && all.allSatisfy { !$0.title.isEmpty && !$0.line.isEmpty }, "\(all.count)")
        let texts = all.flatMap { [$0.title, $0.line, $0.measured ?? "", $0.howToTry ?? ""] }
        check("no switch is described with a long dash", !texts.contains { $0.contains("\u{2014}") }, "")
        let navigation = DashboardNavigation()
        let lost = all.filter { feature in
            guard let place = feature.opens else { return false }
            navigation.tab = .dictionary
            navigation.open(place)
            return navigation.tab == .dictionary
        }
        check("every Try It leads somewhere", lost.isEmpty, lost.map(\.id).joined(separator: ", "))

        let before = all.filter(settings.isOn)
        // V70, V80: what stands in the row of a dictation, and what is in More.
        typealias Act = DictationDetail.Act
        let failed = Act.plan(hasText: false, hasHeard: false, hasRecording: true, canRedo: true, canPlay: false, canTryOther: true)
        check("a dictation without a text begins with Transcribe", failed.row == [Act.transcribe] && failed.more == [Act.delete], "\(failed.row)")
        let gone = Act.plan(hasText: false, hasHeard: false, hasRecording: false, canRedo: true, canPlay: true, canTryOther: true)
        check("without a recording there is nothing to transcribe or play", gone.row.isEmpty && gone.more == [Act.delete], "")
        let kept = Act.plan(hasText: true, hasHeard: true, hasRecording: true, canRedo: true, canPlay: true, canTryOther: true)
        check("a kept recording has Play in the row, where Stop is seen", kept.row == [Act.fix, .cleanAgain, .play] && kept.more == [Act.tryOther, .faster, .transcribeAgain, .delete], "\(kept.row)")
        let plain = Act.plan(hasText: true, hasHeard: true, hasRecording: false, canRedo: true, canPlay: true, canTryOther: false)
        check("an ordinary dictation has Fix and Clean Up Again", plain.row == [Act.fix, .cleanAgain] && plain.more == [Act.delete], "")
        let every = [false, true].flatMap { a in [false, true].flatMap { b in [false, true].flatMap { c in [false, true].flatMap { d in [false, true].map { e in
            Act.plan(hasText: a, hasHeard: b, hasRecording: c, canRedo: d, canPlay: e, canTryOther: true) } } } } }
        check("whatever a dictation is, a recording that can be heard again has its button, and no button is there twice",
            every.allSatisfy { Set($0.row + $0.more).count == ($0.row + $0.more).count && $0.more.last == .delete && $0.row.count <= 3 }, "")
        check("Try It for Play names a button that is on the page", Feature.playAudio.howToTry?.contains("press Play") == true && kept.row.contains(.play), "")
        // V72: Return never teaches an ordinary word.
        let cloud = Corrections.Change(heard: "cloud", wanted: "Claude"), name = Corrections.Change(heard: "Keti", wanted: "Kedi")
        check("Return does not say Always to an ordinary word", !LessonAsk.returnTeaches(cloud) && LessonAsk.warning(cloud)?.contains("\u{201C}cloud\u{201D} is an ordinary word") == true,
            LessonAsk.warning(cloud) ?? "no warning")
        check("for a name Return says Always, and nothing warns", LessonAsk.returnTeaches(name) && LessonAsk.warning(name) == nil, "")
        // V43, V46: two ways off, each named by what is left.
        let four = Set(Self.switchesOf4.split(separator: " ").map(String.init))
        let ids = Set(all.map(\.id))
        let unlisted = ids.filter { !four.contains($0) && !Review.since4.contains($0) }.sorted()
        check("every switch that 4.0 did not have is one that Turn 4.1 Off turns off",
            unlisted.isEmpty && four.isDisjoint(with: Review.since4) && four.count == 80, unlisted.joined(separator: " "))
        all.forEach { settings.setOn($0, true) }
        Review.turnOff41(settings)
        check("Turn 4.1 Off leaves exactly the switches of 4.0 on", Set(all.filter(settings.isOn).map(\.id)) == four.intersection(ids), "")
        check("and no key of captions is taken from the Mac any more", !CaptionHotkeys.wantsKeys(settings), "")
        check("what it turned off is kept outside the page, for the way back", Set(settings[.wereOn41]) == Set(Review.since4).intersection(ids), "")
        Review.turnBackOn(.wereOn41, settings)
        check("Turn 4.1 Back On brings them back", all.allSatisfy(settings.isOn) && settings[.wereOn41].isEmpty, "")
        let rows = Review.new.flatMap { [$0] + Review.followers(of: $0) }
        // Keep on a row that is on leaves alone what the owner switched off in Settings.
        for (row, follower) in [(Feature.captions, Feature.captionsOpen), (.mailLearning, .mailStyle)] {
            settings.setOn(row, true)
            settings.setOn(follower, false)
            Review.turn(row, on: true, settings)
            check("Keep on \(row.id) leaves \(follower.id) off when the owner switched it off", settings.isOn(row) && !settings.isOn(follower), "")
            settings.setOn(follower, true)
            Review.turn(row, on: false, settings)
            let bothOff = !settings.isOn(row) && !settings.isOn(follower)
            Review.turn(row, on: true, settings)
            check("Drop on \(row.id) takes \(follower.id) along, and Keep or the switch brings both back", bothOff && settings.isOn(row) && settings.isOn(follower), "")
        }
        check("Drop on every row under New in 4.1 turns off the same switches", Set(rows.map(\.id)) == Set(Review.since4).intersection(ids), rows.map(\.id).joined(separator: " "))
        check("the rows of captions name the keys they take", Feature.captionsAlone.line.contains("Control-Option-C") && Feature.captionsAlone.line.contains("Control-Option-M"), "")
        check("the line under New in 4.1 says what off is", Review.intro.contains("4.0") && !Review.intro.contains("3.0"), Review.intro)
        Review.turnEverythingOff(settings)
        check("Turn Everything Off is 3.0, and remembers what was on", !all.contains(where: settings.isOn) && settings[.wereOnAll].count == all.count, "")
        Review.turnBackOn(.wereOnAll, settings)
        check("and Turn Back On brings all of it back", all.allSatisfy(settings.isOn) && settings[.wereOnAll].isEmpty, "")
        all.forEach { settings.setOn($0, before.contains($0)) }
        guard let feature = all.first else { return }
        settings.setOn(feature, true)
        settings.setVerdict(feature, .keep)
        settings.turnEverythingOff()
        check("one click turns everything off, and the choices stay", !all.contains(where: settings.isOn) && settings.verdict(feature) == .keep, "")
        let text = Review.choices(settings, trials: nil)
        check("the choices are plain text with every switch by its id",
            all.allSatisfy { text.contains($0.id) } && text.contains("Keep (1)") && text.contains("- \(feature.id): \(feature.title) [off]"), "")
        let known = Set(all.map(\.id))
        check("the page starts with ten that are there, and every small fix is a switch",
            Review.first.count == 10 && Review.small.isSubset(of: known) && Set(Claims.all.keys).isSubset(of: known)
                && Review.small.isDisjoint(with: Review.startHere), "")
        check("what ships switched off stands apart", Review.off.allSatisfy { !$0.isOnByDefault } && !Review.off.isEmpty, "\(Review.off.count)")
        check("the count at the top speaks of what 4.1 adds and the ten", Review.summary(settings).hasSuffix("of \(Review.new.count + 10) decided") && !Review.new.isEmpty, Review.summary(settings))
        settings.setVerdict(feature, .none)
        all.forEach { settings.setOn($0, before.contains($0)) }
    }

    // MARK: What the page claims

    /// T56, T57, T58, T62, T63, T66, T69, T78: What's New says what is true now, from one table.
    private static func claims(_ settings: AppSettings, _ check: Check) {
        let known = Set(Feature.all.map(\.id))
        let unsourced = Claims.all.filter { $0.value.measured != nil && $0.value.source.isEmpty }.map(\.key)
        check("every number on What's New has its source next to it", unsourced.isEmpty && Set(Claims.all.keys).isSubset(of: known), unsourced.joined(separator: " "))
        let shown = Feature.all.compactMap(Review.measured).joined(separator: " / ")
        let withdrawn = [
            "74% to 31%", "96% to 71%", "7.2%", "111 of 129", "33% to 69%", "21 to 40", "one in eight", "255 ms", "72% to 89%",
            "A tie", "Costs the finished text nothing", "8 to 2", "30 in 100", "3 in 100",
        ]
        let left = withdrawn.filter(shown.contains)
        check("no number is left that its lane withdrew, or that is from the set it was tuned on", left.isEmpty && shown.contains("74% to 57%"), left.joined(separator: " / "))
        check("the top of the page has the one number for all of 4.0, and no claim about the meaning",
            Claims.whole.measured?.hasPrefix("Ready to send without a touch: 26% to 59% of 481") == true && !Claims.whole.source.isEmpty
                && !shown.lowercased().contains("meaning changed"), "")
        let tryless = (Review.first + Review.off).filter { Review.howToTry($0) == nil }.map(\.id)
        check("each of the ten, and everything that ships off, has a Try It", tryless.isEmpty, tryless.joined(separator: " "))

        let project = ProjectWords(project: "sotto", types: ["DictationController", "LastWord", "HomeView"], files: ["index.ts"], isEveryday: English.isEverydayWord)
        func heard(_ example: Claims.Example) -> String {
            switch example.rule {
            case .symbols: return SpokenForms.apply(example.said, place: .code).text
            case .project: return project.apply(to: example.said).text
            }
        }
        let failed = Claims.examples.filter { heard($0) != $0.wanted }
        check("every sentence the page asks for does what it says when said to its rule", failed.isEmpty && Claims.examples.count >= 5,
            failed.map { "\($0.said): \(heard($0))" }.joined(separator: " / "))
        let covered = Claims.examples.map { $0.said.lowercased() }
        let loose = Set(Claims.examples.map(\.feature)).sorted().flatMap { id -> [String] in
            guard let feature = Feature.all.first(where: { $0.id == id }) else { return [id] }
            return Claims.quoted(feature.line + " " + (Review.howToTry(feature) ?? "")).filter { said in !covered.contains { $0.contains(said.lowercased()) } }
        }
        check("and every sentence in quotes on those rows is one of them", loose.isEmpty, loose.joined(separator: " / "))

        let untried = Review.first.filter(Review.isUntried)
        check("of the ten, only what was never seen in a real app says so: learning from fixes",
            untried == [.cursorLearn] && Claims.untried == "Untested in real apps", untried.map(\.id).joined(separator: " "))
        check("learning and swapping say what they do in a terminal", Feature.cursorLearn.line.contains("terminal") && Feature.cursorSwap.line.contains("terminal"), "")
        check("no title, line or number says never or always without a check that holds it", Claims.loosePromises.isEmpty,
            "reword it, or name the check in Claims.promises: " + Claims.loosePromises.joined(separator: " "))
        check("the shorter wait is called what it is, and live words say how they were timed",
            !Feature.lastWord.title.lowercased().contains("voice") && Review.measured(.pillLiveWords)?.contains("10 runs") == true
                && Review.measured(.lastWord)?.contains("14 times") == true, "")
        check("Try It for another cleanup names the button that is there",
            Feature.compareCleanup.howToTry?.contains("Try \(AppSettings.CleanupStyle.rewrite.title)") == true, Feature.compareCleanup.howToTry ?? "")
        let was = settings.isOn(.checkedNotes)
        let turned = settings.turn(.checkedNotes, on: true, isOnDisk: { _ in false })
        check("Try It on checked notes leads to the model and switches nothing on with the small one",
            !turned && settings.isOn(.checkedNotes) == was && Review.opens(.checkedNotes) == "settings:notesModel", "")
        check("a quoted sentence is found in a line", Claims.quoted("say \u{201C}one two\u{201D} or \"three\"") == ["one two", "three"], "")
    }

    // MARK: The rule

    private nonisolated static func made(_ unit: Trial.Unit, id: String = "made", setting: String = "nothing") -> Trial {
        Trial(id: id, title: "Made up \(id)", a: "Old", b: "New", unit: unit, setting: setting, current: { _ in .a }, choose: { _, _ in })
    }

    private static func numbers(_ count: Int, _ well: Int) -> TrialNumbers {
        var numbers = TrialNumbers()
        numbers.count = count
        numbers.well = well
        return numbers
    }

    private static func timed(_ times: [Int]) -> TrialNumbers {
        var numbers = TrialNumbers()
        for time in times { numbers.add(well: true, ms: time, day: 0) }
        return numbers
    }

    private static func rule(_ check: Check) {
        let made = made(.dictation)
        check("nobody looks before each side has 200", TrialRule.decide(made, looks: 0, a: numbers(199, 199), b: numbers(400, 100)) == (nil, 0), "")
        let clear = TrialRule.decide(made, looks: 0, a: numbers(200, 150), b: numbers(200, 185))
        check("a side far ahead at the first look wins", clear.outcome == .won(.b) && clear.looks == 1, "\(String(describing: clear.outcome))")
        let close = TrialRule.decide(made, looks: 0, a: numbers(200, 160), b: numbers(200, 172))
        check("a side a little ahead does not", close.outcome == nil && close.looks == 1, "\(String(describing: close.outcome))")
        check("the next look waits for 100 more", TrialRule.decide(made, looks: 1, a: numbers(299, 200), b: numbers(299, 290)) == (nil, 1), "")
        check("at 1,000 a side it ends without a winner", TrialRule.decide(made, looks: 8, a: numbers(1_000, 800), b: numbers(1_000, 815)).outcome == .same, "")

        let slow = timed((0..<60).map { 1_400 + $0 * 3 })
        let slower = TrialRule.harm(made, a: timed((0..<60).map { 1_000 + $0 * 3 }), b: slow)
        check("a side that is 30% slower ends it", slower?.contains("New was slower by 3") == true, slower ?? "nothing")
        check("a side that is 20% slower does not", TrialRule.harm(made, a: timed((0..<60).map { 1_150 + $0 * 3 }), b: slow) == nil, "")
        check("by day nothing but a look ends it: a slow day says nothing about a side",
            TrialRule.harm(Self.made(.day), a: timed((0..<60).map { 1_000 + $0 * 3 }), b: slow) == nil, "")
        var (few, many) = (numbers(200, 180), numbers(200, 180))
        (few.asked, few.refused, many.asked, many.refused) = (200, 6, 200, 32)
        check("cleanup skipped twice as often ends it", TrialRule.harm(made, a: few, b: many)?.contains("skipped twice as often") == true, "")
        (many.refused, few.refused) = (8, 4)
        check("eight against four refusals is chance", TrialRule.harm(made, a: few, b: many) == nil, "")
        check("the middle time is one that a single slow dictation does not move", timed([1_000, 1_000, 1_000, 16_000]).time == 2_000, "")

        check("by day the sides go A B B A, and the first day is the way of 3.0", (0..<8).map { Trial.daySide($0) } == [.a, .b, .b, .a, .a, .b, .b, .a], "")
        check("the sides of a dictation survive being written down",
            Trial.sides(in: Trial.variant(["prompt": .b, "sound": .a])) == ["prompt": .b, "sound": .a] && Trial.variant([:]) == nil, "")
    }

    // MARK: Chance

    private nonisolated static func gauss(_ random: inout Random) -> Double {
        (-2 * log(max(random.unit(), 1e-12))).squareRoot() * cos(2 * .pi * random.unit())
    }

    /// A made-up Mac and its owner: what differs between the sides, and what does not.
    private struct World: Sendable {
        var name = ""
        var unit = Trial.Unit.dictation
        var wellA = 0.8
        var wellB = 0.8
        var refused = 0.04
        /// How far the days differ among themselves, in what goes well and in the logarithm of the times.
        var dayShare = 0.05
        var dayTime = 0.0
        /// Dictations nobody could see.
        var unseen = 0.3
    }

    /// One made-up trial to its end, one dictation after the other. The rule is
    /// asked after every one of them, as in real use. Times spread as widely as
    /// real ones: most near a second, some many times that.
    private nonisolated static func play(_ world: World, _ random: inout Random) -> TrialOutcome {
        let trial = made(world.unit)
        var (a, b) = (TrialNumbers(), TrialNumbers())
        var (looks, day) = (0, 0)
        var block: [Trial.Side] = []
        while true {
            let (shareShift, timeShift) = (world.dayShare * gauss(&random), world.dayTime * gauss(&random))
            for _ in 0..<(20 + Int(random.unit() * 60)) {
                let side: Trial.Side
                if world.unit == .day {
                    side = Trial.daySide(day)
                } else {
                    if block.isEmpty { block = [.a, .a, .b, .b].shuffled(using: &random) }
                    side = block.removeLast()
                }
                let share = min(0.99, max(0.3, (side == .a ? world.wellA : world.wellB) + shareShift))
                let went: Bool? = random.unit() < world.unseen ? nil : random.unit() < share
                let (refused, ms) = (random.unit() < world.refused, Int(exp(7 + timeShift + 0.8 * gauss(&random))))
                if side == .a { a.add(well: went, asked: true, refused: refused, ms: ms, day: day) } else { b.add(well: went, asked: true, refused: refused, ms: ms, day: day) }
                let (outcome, next) = TrialRule.decide(trial, looks: looks, a: a, b: b)
                if let outcome { return outcome }
                looks = next
            }
            day += 1
        }
    }

    private struct Tally: Sendable {
        var winners = 0
        var forB = 0
        var stopped = 0
    }

    private nonisolated static let runs = 3_000

    /// 3,000 trials, on all cores.
    private nonisolated static func tally(_ world: World) async -> Tally {
        await withTaskGroup(of: Tally.self) { group in
            let parts = 30
            for part in 0..<parts {
                group.addTask {
                    var random = Random(state: UInt64(part) * 7_919 + 4)
                    var tally = Tally()
                    for _ in 0..<runs / parts {
                        switch play(world, &random) {
                        case .won(let side):
                            tally.winners += 1
                            if side == .b { tally.forB += 1 }
                        case .stopped: tally.stopped += 1
                        case .same: break
                        }
                    }
                    return tally
                }
            }
            return await group.reduce(into: Tally()) { $0.winners += $1.winners; $0.forB += $1.forB; $0.stopped += $1.stopped }
        }
    }

    private static func chance(_ check: Check) async {
        func percent(_ count: Int) -> String { String(format: "%.1f%%", Double(count) * 100 / Double(runs)) }
        // Nothing differs between the sides, in Macs that are calm and in ones that are not.
        for world in [
            World(name: "by dictation"),
            World(name: "by dictation, cleanup refuses 1 in 100", refused: 0.01),
            World(name: "by dictation, cleanup refuses 1 in 5", refused: 0.2),
            World(name: "by dictation, days differ by 30% in time", dayShare: 0.1, dayTime: 0.3),
            World(name: "by day", unit: .day),
            World(name: "by day, days differ by 40% in time", unit: .day, dayShare: 0.1, dayTime: 0.4),
        ] {
            let same = await tally(world)
            check("the same thing on both sides, \(world.name): a guard is right 95 times in 100, and winners are rare",
                same.stopped < runs / 20 && same.winners < runs * 6 / 100 && (world.unit == .dictation || same.stopped == 0),
                "a winner in \(percent(same.winners)), ended early in \(percent(same.stopped))")
        }
        let better = await tally(World(wellB: 0.86))
        check("80% against 86% going well is found in most trials, and hardly ever the wrong way", better.forB > runs * 6 / 10 && better.winners - better.forB < runs / 200, "found in \(percent(better.forB))")
        let clear = await tally(World(wellB: 0.9))
        check("80% against 90% is found nearly always", clear.forB > runs * 9 / 10, "found in \(percent(clear.forB))")
        let days = await tally(World(unit: .day, wellB: 0.9))
        check("80% against 90% is found by day", days.forB > runs * 7 / 10 && days.winners - days.forB < runs / 200, "found in \(percent(days.forB))")
    }

    // MARK: Trials never write a setting

    private static func trials(_ model: AppModel, _ check: Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a desk for trials", false, "") }
        let settings = model.settings
        let on = Feature.all.filter(settings.isOn)
        defer { Feature.all.forEach { settings.setOn($0, on.contains($0)) } }
        settings.setOn(.trials, true)
        settings[.trials] = []
        settings.reset(.startSound)
        settings.setOn(.pillLiveWords, true)
        settings.setOn(.cleanupPrompt, true)
        settings.playSounds = true
        settings.cleanupEnabled = true
        defer { (settings.playSounds, settings.cleanupEnabled) = (false, false) }
        let trials = Trials(store: desk.store, settings: settings)
        desk.controller.trials = trials
        var clock = Date()
        trials.now = { clock }
        func live(_ sides: Trial.Sides) -> Bool { Trial.liveWords.side(settings, sides) == .b }
        desk.hears(Array(repeating: "one two three four", count: 20))
        func dictate() async -> String {
            await desk.dictate()
            await desk.settle()
            return desk.store.items.first?.id ?? ""
        }

        // Two trials run through a day of each side. What the owner set stays.
        func set() -> [Bool] { [settings.isOn(.pillLiveWords), settings.isOn(.cleanupPrompt), settings[.startSound]] }
        let words = Trial.of(.pillLiveWords, id: "words", title: "Words while you talk", unit: .day, notice: "")
        trials.catalogue = [.startSound, words, .cleanupPrompt]
        check("a trial of a switch starts", trials.start(words) && trials.start(.cleanupPrompt), "")
        check("one at a time by day: the second one waits and says for whom",
            !trials.start(.startSound) && trials.blocked(.startSound)?.contains("Words while you talk") == true, trials.blocked(.startSound) ?? "")
        var kept = set() == [true, true, true]
        var seen: [Bool] = []
        for _ in 0..<4 {
            let id = await dictate()
            seen.append(live(trials.sides(of: id)))
            kept = kept && set() == [true, true, true]
            clock.addTimeInterval(86_400)
        }
        check("by day the ways go round, and no setting was ever written", seen == [false, true, true, false] && kept, "\(seen)")

        // The four ways a trial used to come back from the dead.
        settings.turnEverythingOff()
        let id = await dictate()
        check("Turn Everything Off holds: the trials ended, and nothing is on after the next dictation",
            trials.running.isEmpty && !Feature.all.contains(where: settings.isOn) && desk.store.runs[id]?.variant == nil && !live(trials.sides(of: id)), "")
        check("and that is said", trials.said?.contains("ended") == true, trials.said ?? "nothing")
        settings.setOn(.trials, true)
        settings.setOn(.pillLiveWords, true)
        clock = Date()
        _ = await dictate()
        check("Trials on again does not wake an ended one", trials.running.isEmpty, "")

        trials.start(words)
        let during = await dictate()
        settings.setOn(.pillLiveWords, false)
        check("the owner's own change ends the trial of that setting at once and stays",
            trials.state("words")?.outcome == .stopped("You changed the setting yourself.") && !settings.isOn(.pillLiveWords) && trials.sides(of: during).isEmpty
                && trials.said?.contains("Words while you talk") == true, trials.said ?? "")
        _ = await dictate()
        check("also after the next dictation", !settings.isOn(.pillLiveWords), "")
        settings.setOn(.pillLiveWords, true)
        settings.setOn(.cleanupPrompt, true)
        trials.start(.cleanupPrompt)
        settings[.soundVolume] = 0.5
        check("another setting is no reason to end it", trials.running.map(\.id) == ["prompt"], "")
        settings.reset(.soundVolume)
        // Drop on What's New.
        settings.setVerdict(.cleanupPrompt, .drop)
        settings.turn(.cleanupPrompt, on: false)
        check("Drop during a trial drops it for good", trials.running.isEmpty && !settings.isOn(.cleanupPrompt), "")
        settings.setVerdict(.cleanupPrompt, .none)
        settings.setOn(.cleanupPrompt, true)

        // A quit in the middle: another start reads the same state, and has nothing to put back.
        trials.start(words)
        clock.addTimeInterval(86_400)
        _ = await dictate()
        let next = Trials(store: desk.store, settings: settings)
        check("after a quit or a crash in the middle the settings are the owner's", next.running.map(\.id) == ["words"] && settings.isOn(.pillLiveWords), "")
        settings[.trials] = []

        // Nothing to try.
        let sound = Trials(store: desk.store, settings: settings)
        desk.controller.trials = sound
        settings.playSounds = false
        check("a trial whose two ways are the same does not start, and says why", !sound.start(.startSound) && sound.blocked(.startSound) == "Sounds are off.", "")
        settings.playSounds = true
        sound.start(.startSound)
        settings.setOn(.pillSounds, true)
        settings[.soundSet] = .none
        let silent = await dictate()
        check("while its setting does nothing, no dictation gets a side", desk.store.runs[silent]?.variant == nil && sound.deciding(.startSound)?.contains("silent") == true, sound.deciding(.startSound) ?? "")
        settings.reset(.soundSet)

        // The sound itself, on both days, with the setting on.
        sound.now = { clock }
        clock = Date()
        PillSounds.played = []
        _ = await dictate()
        let withSound = PillSounds.played.contains(.start)
        clock.addTimeInterval(86_400)
        PillSounds.played = []
        _ = await dictate()
        check("the start sound is there on its day and not on the other", withSound && !PillSounds.played.contains(.start) && settings[.startSound], "")
        sound.stop("sound")
        PillSounds.played = []
        _ = await dictate()
        check("and there again as soon as the trial is over", PillSounds.played.contains(.start), "")

        // Each dictation keeps its own side, however many are on their way.
        settings[.trials] = []
        desk.controller.trials = trials
        trials.start(.cleanupPrompt)
        desk.models.polish = .ready
        desk.hears(Array(repeating: "one two three four", count: 4), after: 0.6)
        var asked: [String: Trial.Side] = [:]
        let cleanup = desk.controller.chain.steps[.cleanup]
        desk.controller.chain.steps[.cleanup] = { draft, _ in
            asked[draft.id] = draft.context.sides["prompt"]
            let isFour = CleanupStep.plan(settings, draft.context).prompt != nil
            if isFour != (draft.context.sides["prompt"] == .b) { asked[draft.id] = nil }
            return draft
        }
        var atKeyDown: [Bool] = []
        var texts: Set<String> = []
        for _ in 0..<4 {
            desk.controller.hotkeyDown()
            atKeyDown.append(desk.controller.recordingID.flatMap { desk.store.runs[$0]?.variant }?.contains("prompt=") == true)
            await DictationTests.pause(0.4)
            desk.controller.hotkeyUp()
            await DictationTests.wait { !desk.controller.isRecording }
            texts.insert(Review.choices(settings, trials: trials))
        }
        await desk.settle()
        let drawn = desk.store.items.prefix(4).map { ($0.id, Trial.sides(in: desk.store.runs[$0.id]?.variant)["prompt"]) }
        check("a side is drawn at key down, before anything is cleaned ahead", atKeyDown == [true, true, true, true], "\(atKeyDown)")
        check("and four dictations on their way are each cleaned with their own", drawn.allSatisfy { $0.1 != nil && asked[$0.0] == $0.1 } && Set(drawn.map(\.1)).count == 2, "")
        check("no report tells the side of the last dictation", texts.count == 1 && texts.first?.contains("[on, a test is running]") == true, "\(texts.count)")
        desk.controller.chain.steps[.cleanup] = cleanup
        trials.stop("prompt")
        settings[.trials] = []
    }

    // MARK: What became of a dictation, in one place

    private static func fates(_ check: Check) {
        func fate(_ edit: (inout Dictation, inout DictationRun) -> Void) -> Fate {
            var (item, run) = (Dictation(id: "x", createdAt: Date()), DictationRun())
            item.status = .done
            (run.landing, run.fieldReadable, run.watched, run.cleanup) = (Landing.seen.rawValue, true, true, DictationRun.Cleanup.used.rawValue)
            edit(&item, &run)
            return Fate(item, run)
        }
        check("seen to the end and left alone went well", fate { _, _ in } == .well, "")
        let missed = [Landing.noField, .moved, .unread, .notAllowed]
        check("a text that never arrived did not go well", missed.allSatisfy { landing in fate { $1.landing = landing.rawValue; $1.watched = nil } == .missed }, "")
        check("one Escape stopped did not", fate { $1.cleanup = "stopped" } == .cancelled && fate { $1.landing = "stopped" } == .cancelled, "")
        check("where nobody could see, nobody says it went well",
            fate { $1.watched = nil; $1.fieldReadable = false } == .unknown && fate { $1.watched = false } == .unknown && fate { $1.landing = "copied"; $1.watched = nil } == .unknown
                && fate { $1.landing = nil; $1.watched = nil } == .unknown && Fate.unknown.wentWell == nil, "")
        check("every sign of trouble counts, also where nobody could see",
            fate { $1.undone = true } == .undone && fate { $1.swappedToHeard = true; $1.watched = nil } == .undone && fate { $1.redone = true; $1.watched = nil } == .changed
                && fate { $1.edited = true; $1.watched = nil } == .changed && fate { $1.again = true; $1.watched = nil } == .saidAgain, "")
        check("notes, drafts and edits by voice are in no count", fate { $1.job = "note" } == .aside && fate { $1.cleanup = "edit.length" } == .aside && fate { item, _ in item.replacedText = "old" } == .well, "")
        check("the prompt is only judged where the model was asked",
            ["used", "unchanged", "length", "timeout"].allSatisfy(DictationRun.asksCleanup) && ["off", "tooShort", "clean", "snippet", "stopped", "notLoaded"].allSatisfy { !DictationRun.asksCleanup($0) }, "")
    }

    /// What the pill and History do to a dictation is counted, and never forgotten again.
    private static func outcomesKept(_ model: AppModel, _ check: Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a desk for what became of it", false, "") }
        let (settings, front) = (model.settings, desk.controller.contextSource)
        settings.audioRetention = .forever
        settings.setOn(.pillEndings, true)
        var context = DictationContext(appName: "Made up", bundleID: "made.up")
        context.appKind = .chat
        desk.controller.contextSource = { ContextReading(context) }
        defer { desk.controller.contextSource = front }
        desk.hears(["first of these texts", "second one of them", "third text of these", "third text said better"])
        func dictate() async -> String {
            await desk.dictate()
            await desk.settle()
            return desk.store.items.first?.id ?? ""
        }
        let first = await dictate()
        check("the time to the text begins when the key comes up, not after the last word was let in",
            (desk.store.runs[first]?.ms?["tail"] ?? 0) >= 150 && (desk.store.runs[first]?.ms?["total"] ?? 0) >= (desk.store.runs[first]?.ms?["tail"] ?? 0), "\(desk.store.runs[first]?.ms ?? [:])")
        desk.controller.undoPaste()
        check("Undo on the pill is counted", desk.store.runs[first]?.undone == true, "")
        let second = await dictate()
        desk.controller.pasteWhatISaid()
        check("What I said on the pill is counted", desk.store.runs[second]?.swappedToHeard == true, "")
        await DictationTests.pause(0.3)
        let third = await dictate()
        desk.store.updateRun(third) { ($0.variant, $0.again, $0.landing) = ("sound=a", true, "read") }
        desk.controller.retranscribe(third)
        await desk.settle()
        let run = desk.store.runs[third]
        check("heard again, it stays the dictation it was: its side, its end and that it was not good enough",
            desk.store.item(third)?.rawText == "third text said better" && run?.variant == "sound=a" && run?.again == true && run?.landing == "read" && run?.redone == true && run?.ms?["total"] != nil,
            "\(String(describing: run?.redone))")
        desk.controller.replaceCleaned(first, with: "Another text.")
        check("so is one that was replaced", desk.store.runs[first]?.redone == true, "")
        settings.audioRetention = .untilTranscribed
    }

    /// Another version goes through the steps of a dictation.
    private static func another(_ model: AppModel, _ check: Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a desk for another version", false, "") }
        let settings = model.settings
        settings.cleanupEnabled = true
        settings.setOn(.cleanupTakeBack, true)
        settings.setOn(.snippets, true)
        settings.setOn(.cleanupQuick, false)
        defer { settings.cleanupEnabled = false }
        desk.models.polish = .ready
        nonisolated(unsafe) var messages: [String] = []
        await model.cleaner.setReplay("pretended", replay: { messages.append($0); return CleanupWriting(text: "Let's meet at four.", isCutOff: false) }, record: nil)
        let id = "another"
        _ = try? desk.store.beginRecording(id: id, targetApp: "Notes", audioFile: "none")
        desk.store.update(id) {
            ($0.rawText, $0.status) = ("Let's meet at three. Scratch that. Let's meet at four.", .done)
        }
        let result = try? await desk.controller.cleanAnother(id, style: .rewrite).get()
        check("what was taken back stays out of another version", result == "Let's meet at four." && !messages.isEmpty && !messages.contains { $0.contains("Let's meet at three") }, "\(result ?? "nothing"), \(messages.count) asked")
        await model.cleaner.setReplay("", replay: nil, record: nil)

        var steps: [DictationChain.Name] = []
        var sides: [Trial.Side?] = []
        for name in DictationChain.Name.allCases {
            desk.controller.chain.steps[name] = { draft, tools in
                steps.append(name)
                if name == .cleanup { sides.append(tools.clean == nil ? nil : draft.context.sides["prompt"]) }
                return draft
            }
        }
        _ = await BlindQuestion.prompt.clean(desk.store.item(id)!, .a, desk.controller)
        _ = await BlindQuestion.prompt.clean(desk.store.item(id)!, .b, desk.controller)
        let wanted: [DictationChain.Name] = [.sendWords, .spokenForms, .directory, .cleanup]
        check("both texts of a pair go through every step between hearing and pasting", steps == wanted + wanted && sides == [.a, .b], "\(steps)")
        desk.store.updateRun(id) { $0.job = PillJob.edit.rawValue }
        let edit = await desk.controller.cleanAnother(id)
        check("an edit by voice has no other version", (try? edit.get()) == nil && steps.count == 8, "")

        // The ids of dictations that are gone go too.
        let choices = BlindChoices(store: desk.store, settings: settings, controller: desk.controller)
        var count = BlindCount(id: "prompt")
        count.seen = [id, "gone"]
        settings[.blind] = [count]
        choices.forgetGone()
        check("only dictations that still exist are remembered as shown", choices.count("prompt").seen == [id], "")
        settings[.blind] = []
    }

    // MARK: Drawing

    private static func drawing(_ model: AppModel, _ check: Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a desk for trials", false, "") }
        let settings = model.settings
        let trials = Trials(store: desk.store, settings: settings)
        desk.controller.trials = trials
        settings.setOn(.trials, true)
        settings[.trials] = []
        settings.reset(.startSound)

        settings.playSounds = true
        defer { settings.playSounds = false }
        let made = made(.dictation)
        trials.catalogue += [made]
        check("a trial starts with one call", trials.start(.startSound) && trials.running.map(\.id) == ["sound"], "")
        check("one by dictation runs beside one by day", trials.start(made), "")

        // The side is in the row before the speech model has said a word.
        desk.hears(["one two three four", "five six seven eight", "nine ten eleven twelve", "thirteen fourteen fifteen sixteen"], after: 0.3)
        await desk.dictate()
        await DictationTests.wait { desk.store.items.first?.status == .transcribing }
        let first = desk.store.items.first?.id ?? ""
        let early = desk.store.runs[first]?.variant
        try? desk.store.reload()
        check("the sides are saved with the row, where a recovery finds them",
            early != nil && desk.store.runs[first]?.variant == early && desk.store.item(first)?.status == .transcribing, early ?? "none")
        await desk.settle()
        check("and they are still there when the dictation is done", desk.store.runs[first]?.variant == early && desk.store.runs[first]?.ms?["total"] != nil, "")
        for _ in 0..<3 {
            await desk.dictate()
            await desk.settle()
        }
        let sides = desk.store.items.map { Trial.sides(in: desk.store.runs[$0.id]?.variant) }
        check("four dictations in a row get each side twice", sides.filter { $0["made"] == .a }.count == 2 && sides.filter { $0["made"] == .b }.count == 2, "")
        check("what changes by day has one side for the whole day", sides.allSatisfy { $0["sound"] == .a }, "")
        check("while a trial runs, no report says which side did what", !trials.report().contains("went well") && trials.report().contains("of 200 a side"), "")
        // Nobody saw how these ended: no share, but a count.
        func tally() -> [Int] {
            guard let state = trials.state("made") else { return [] }
            let (a, b) = trials.numbers(state)
            return [a.count + b.count, a.well + b.well, a.unknown + b.unknown]
        }
        let unseen = tally()
        desk.store.updateRun(desk.store.items[0].id) { ($0.landing, $0.watched) = (Landing.seen.rawValue, true) }
        desk.store.updateRun(desk.store.items[1].id) { $0.landing = Landing.noField.rawValue }
        check("only what was seen is in the tally, and the rest is counted apart", unseen == [0, 0, 4] && tally() == [2, 1, 2], "\(unseen) \(tally())")
        check("only ids, dates and counts are kept about a trial",
            (try? JSONEncoder().encode(trials.states)).flatMap { String(data: $0, encoding: .utf8) }.map { !$0.contains("one two") && !$0.contains("Start sound") } == true, "")

        // An end: the winner is named, and the owner's setting is what it was.
        var (a, b) = (numbers(200, 150), numbers(200, 190))
        a.days = [3: .init(count: 200, well: 150)]
        b.unknown = 40
        trials.madeUp["made"] = (a, b)
        trials.review()
        let ended = trials.state("made")
        check("a trial that is decided ends, with its sums and nothing by day",
            ended?.outcome == .won(.b) && ended?.isRunning == false && ended?.a?.count == 200 && ended?.a?.days.isEmpty == true, "")
        trials.madeUp["made"] = nil
        check("its numbers stay after the end", trials.state("made").map { trials.numbers($0).b.well } == 190 && trials.report().contains("New won") && trials.report().contains("40 could not be seen"), trials.report())
        trials.stop("sound")
        check("a trial the owner stops says so", trials.state("sound")?.outcome == .stopped("You stopped it.") && settings[.startSound], "")
        trials.choose("sound", .b)
        check("Use puts the chosen side to work", !settings[.startSound], "")
        settings.reset(.startSound)
        trials.clear("made")
        trials.clear("sound")
        check("cleared trials are gone and can start again", trials.states.isEmpty && trials.blocked(.startSound) == nil, "")

        // 4.2: no test starts by itself, and the one that did ends with the update.
        trials.catalogue = Trial.all
        check("no test starts by itself", Trial.first.isEmpty, Trial.first.map(\.id).joined(separator: " "))
        let says = Feature.trials.line + " " + (Review.howToTry(.trials) ?? "")
        check("and the switch Tests does not say that one runs", !says.contains("runs") && says.contains("None starts by itself") && says.contains("press Start"), says)
        let today = Trial.day(trials.now())
        // Its second day is a silent one.
        settings[.trials] = [TrialState(id: Trial.startSound.id, started: trials.now().addingTimeInterval(-86_400), firstDay: today - 1)]
        let silent = trials.state("sound")?.side(on: today) == .b && trials.deciding(.startSound) != nil
        settings.reset(.soundTestEnded)
        trials.endUnasked()
        let unasked = trials.state("sound")
        check("the start sound test that began by itself ends with the update, on a silent day too, and the sound follows its switch",
            silent && trials.running.isEmpty && unasked?.ended != nil && unasked?.outcome == TrialOutcome.stopped("The start sound follows its switch again.")
                && trials.deciding(.startSound) == nil && Trial.startSound.side(settings, trials.sides(of: "none")) == .a && settings[.startSound],
            "\(silent) \(trials.running.map(\.id))")
        let again = trials.start(.startSound)
        trials.endUnasked()
        check("one the owner starts afterwards goes on", again && trials.running.map(\.id) == ["sound"], "\(again) \(trials.running.map(\.id))")
        settings[.trials] = [TrialState(id: Trial.liveWords.id, started: trials.now(), firstDay: today)]
        settings.reset(.soundTestEnded)
        trials.endUnasked()
        check("and another test that runs is left alone", trials.running.map(\.id) == ["words"], trials.running.map(\.id).joined(separator: " "))
        settings[.trials] = []
        settings.reset(.soundTestEnded)
        check("a switch nobody is trying says nothing about a trial", trials.deciding(.pillLiveWords) == nil && !trials.decides(.pillLiveWords), "")
        settings.reset(.startSound)
    }

    // MARK: What became of a dictation

    private static func outcomes(_ model: AppModel, _ check: Check) async {
        check("two texts are compared word by word",
            WordDiff.parts(from: "ship the keti build", to: "ship the Kedi build now")
                == [.same("ship"), .same("the"), .gone("keti"), .new("Kedi"), .same("build"), .new("now")], "")
        check("a changed word counts once, case and commas do not",
            WordDiff.changed(from: "ship the keti build", to: "Ship the Kedi build,", loose: true) == 1
                && WordDiff.changed(from: "one two", to: "One two.", loose: true) == 0 && WordDiff.changed(from: "a b c", to: "a c", loose: true) == 1, "")

        guard let desk = try? DictationTests.Desk(model) else { return check("a desk for outcomes", false, "") }
        desk.hears(["book the ferry before friday please", "book the ferry before friday", "now something else entirely"])
        for _ in 0..<3 {
            await desk.dictate()
            await desk.settle()
        }
        let items = desk.store.items
        let redone = items.map { desk.store.runs[$0.id]?.again == true }
        check("nearly the same said again within a minute marks the first try, and only that", redone == [false, false, true], "\(redone)")

        desk.controller.saveEdit(items[0].id, text: "Now something else, entirely different.")
        var quality = Quality.of(desk.store)
        check("the Quality page counts changed and said again, and what it could not see apart",
            quality.all == 3 && quality.count(.unknown) == 1 && quality.count(.changed) == 1 && quality.count(.saidAgain) == 1 && quality.known == 2 && quality.timed == 3 && quality.middle != nil,
            "\(quality.fates)")
        check("an app nobody could look into shows no rate of fixes", quality.apps.first?.seen == 0 && quality.apps.first?.perHundred == nil, "")
        desk.store.updateRun(items[1].id) { ($0.landing, $0.watched, $0.fieldReadable) = (Landing.seen.rawValue, true, true) }
        desk.store.updateRun(items[0].id) { $0.fieldReadable = true }
        quality = Quality.of(desk.store)
        check("one that was seen to stay as it was is left as it was", quality.count(.well) == 1 && quality.count(.saidAgain) == 1 && quality.count(.unknown) == 0, "\(quality.fates)")
        check("words fixed are counted by week and app", quality.weeks.count == 1 && quality.weeks[0].fixed == 1 && quality.weeks[0].dictations == 3 && quality.apps.first?.fixed == 1, "")
        check("with three dictations it says there is too little to tell", quality.known < Quality.enough && quality.weeks[0].perHundred == nil, "")
        guard let next = try? DictationTests.Desk(model) else { return check("a desk for a short remark", false, "") }
        next.hears(["please open the big window now", "please look at the open question of the big window in the new house and now write a long letter about it to the owner of the garden"])
        for _ in 0..<2 {
            await next.dictate()
            await next.settle()
        }
        check("a short remark before a long request was not said again", next.store.items.allSatisfy { next.store.runs[$0.id]?.again != true }, "")
        check("times read as seconds", Quality.seconds(840) == "0.84 s" && Quality.seconds(12_300) == "12.3 s", Quality.seconds(840))
        check("every refusal has a reason in words", CleanupRefusal.allCases.allSatisfy { !Outcomes.reason($0).isEmpty }, "")
    }

    // MARK: Heard, delivered, corrected

    private static func texts(_ model: AppModel, _ check: Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a desk for texts", false, "") }
        let settings = model.settings
        settings.setOn(.threeTexts, true)
        desk.hears(["ship the keti build tonight", "ship the keti build tomorrow", "send the keti notes", "call the keti office"])
        desk.store.saveTerms([VocabularyTerm(text: "Kedi", aliases: ["keti"], fixCase: true)])
        await desk.dictate()
        await desk.settle()
        let id = desk.store.items.first?.id ?? ""
        desk.store.deleteTerms(Set(desk.store.terms.map(\.id)))
        desk.controller.saveEdit(id, text: "Ship the Kedi build tonight, please.")
        var item = desk.store.item(id)
        check("a correction keeps what was heard, what was delivered and what the owner made of it",
            item?.rawText == "ship the keti build tonight" && item?.sentText == "ship the Kedi build tonight" && item?.cleanText == "Ship the Kedi build tonight, please.",
            "")
        desk.controller.saveEdit(id, text: "Ship the Kedi build tonight.")
        try? desk.store.reload()
        item = desk.store.item(id)
        check("a second correction leaves the delivered text alone, also after a restart",
            item?.sentText == "ship the Kedi build tonight" && item?.cleanText == "Ship the Kedi build tonight." && desk.store.runs[id]?.edited == true, "")
        check("delivered text is sealed on disk",
            ((try? desk.store.db.query("SELECT sent_enc FROM dictation_sent") { $0.blob(0) }) ?? []).compactMap { $0 }.allSatisfy {
                String(data: $0, encoding: .utf8)?.contains("Kedi") != true
            }, "")

        // Replay: the Directory knows the word again, so the same dictation comes out right now.
        await desk.dictate()
        await desk.settle()
        let second = desk.store.items.first?.id ?? ""
        desk.controller.saveEdit(second, text: "ship the Kedi build tomorrow")
        desk.store.saveTerms([VocabularyTerm(text: "Kedi", aliases: ["keti"], fixCase: true)])
        let tools = DictationTools(store: desk.store, settings: settings, models: desk.models, transcriber: model.transcriber, cleaner: model.cleaner)
        let totals = await Replay.totals(desk.store, vault: model.vault, chain: desk.controller.chain, tools: tools, canHear: false)
        check("a replay counts the words that still differ from what was wanted",
            totals.corrected == 2 && totals.wrongBefore == 1 && totals.wrongNow == 0 && totals.better == 1 && totals.worse == 0, "\(totals)")
        // The app's kind decides how symbols are written: without it a replay differs from itself.
        var kinds: [AppKind?] = []
        var order: [DictationChain.Name] = []
        var spy = desk.controller.chain
        for name in DictationChain.correcting { spy.steps[name] = { draft, _ in order.append(name); if name == .cleanup { kinds.append(draft.context.appKind) }; return draft } }
        spy.steps[.hear] = { draft, _ in var draft = draft; draft.heard = "ship it"; return draft }
        desk.store.items.forEach { desk.store.updateRun($0.id) { $0.appKind = AppKind.terminal.rawValue } }
        desk.store.updateRun(second) { $0.job = PillJob.edit.rawValue }
        _ = await Replay.totals(desk.store, vault: model.vault, chain: spy, tools: tools, canHear: true)
        desk.store.updateRun(second) { $0.job = nil }
        check("a replay knows the kind of app, takes every step, and leaves edits by voice out", kinds == [.terminal] && order == DictationChain.correcting, "\(kinds) \(order)")
        let report = Replay.text(totals)
        check("and prints totals, never words", !report.lowercased().contains("kedi") && !report.contains("ship") && report.contains("2 corrected dictations"), report)
        check("a replay saves nothing", desk.store.item(second)?.cleanText == "ship the Kedi build tomorrow" && desk.store.item(second)?.sentText == "ship the keti build tomorrow", "")

        // T29: a machine never writes over what the owner corrected.
        // The owner wants it written their way here. Clean Up Again would write the Directory's word over it.
        await desk.dictate()
        await desk.settle()
        let own = desk.store.items.first?.id ?? ""
        desk.controller.saveEdit(own, text: "Please send the keti notes")
        desk.controller.repolish(own)
        await desk.settle()
        let offered = desk.controller.offers[own]
        check("Clean Up Again leaves a correction alone and offers its text beside it",
            desk.store.item(own)?.cleanText == "Please send the keti notes" && desk.store.item(own)?.sentText == "send the Kedi notes"
                && offered == "Please send the Kedi notes", offered == nil ? "no offer" : "")
        let changed = Quality.of(desk.store).count(.changed)
        desk.controller.useOffer(own)
        check("taking the offer is the owner\u{2019}s choice: the text is Sotto\u{2019}s again no correction of theirs, but not what was delivered either",
            desk.store.item(own)?.deliveredText == offered && desk.store.item(own)?.sentText == nil && desk.store.runs[own]?.edited != true
                && desk.controller.offers[own] == nil && desk.store.runs[own]?.redone == true && Quality.of(desk.store).count(.changed) == changed, "")
        desk.controller.saveEdit(own, text: "send the Kedi notes today")
        desk.controller.replaceCleaned(own, with: "Send the Kedi notes.")
        check("Replace after Try Rewrite does the same", desk.store.item(own)?.sentText == nil && desk.store.item(own)?.cleanText == "Send the Kedi notes.", "")

        // T32: Return in History and the menu bar\u{2019}s list paste the way a dictation is delivered.
        let board = NSPasteboard.withUniqueName()
        var pressed = 0
        var kind = FieldKind.secure
        let before = (settings.isOn(.cursorLanding), settings.isOn(.cursorContext), OutputService.outlet.landing)
        settings.setOn(.cursorLanding, true)
        settings.setOn(.cursorContext, true)
        OutputService.outlet.landing = .init(
            clipboard: board, front: { 77 }, focus: { _, _ in .init(node: nil, around: .init(kind: kind), isPassword: kind == .secure) },
            press: { _ in
                pressed += 1
                return true
            })
        if let item = desk.store.item(own) {
            let secret = await desk.controller.pasteAgain(item)
            check("an earlier dictation is not pasted into a password field, and it says so",
                !secret.pasted && secret.needsPaste && pressed == 0 && secret.message.contains("\u{2318}V"), secret.message)
            kind = .notText
            let nowhere = await desk.controller.pasteAgain(item)
            // Tried, because many web apps take it, and nobody read it.
            check("where nobody takes the text it does not say Pasted", !nowhere.pasted && nowhere.needsPaste && pressed == 1 && !nowhere.message.hasPrefix("Pasted"), nowhere.message)
        }
        settings.setOn(.cursorLanding, before.0)
        settings.setOn(.cursorContext, before.1)
        OutputService.outlet.landing = before.2
        board.releaseGlobally()

        desk.store.delete(id)
        let left = ((try? desk.store.db.query("SELECT id FROM dictation_sent") { $0.text(0) }) ?? []).compactMap { $0 }
        check("the delivered text goes with its dictation", left == [second], "\(left.count)")

        settings.setOn(.threeTexts, false)
        await desk.dictate()
        await desk.settle()
        let third = desk.store.items.first?.id ?? ""
        desk.controller.saveEdit(third, text: "call the Kedi office today")
        check("with the switch off a correction replaces the text, as in 3.0",
            desk.store.item(third)?.sentText == nil && desk.store.item(third)?.cleanText == "call the Kedi office today", "")
        settings.setOn(.threeTexts, true)
        desk.store.deleteAll()
        check("Delete Everything takes the delivered texts along",
            ((try? desk.store.db.query("SELECT id FROM dictation_sent") { $0.text(0) }) ?? []).isEmpty, "")
    }

    // MARK: Recordings

    private static func recordings(_ model: AppModel, _ check: Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a desk for recordings", false, "") }
        let settings = model.settings
        settings.audioRetention = .untilTranscribed
        settings.reset(.keepRecordings)
        desk.hears(["first of four words", "second of four words", "second of four words", "third of four words"])
        func dictate() async -> String {
            await desk.dictate()
            await desk.settle()
            return desk.store.items.first?.id ?? ""
        }
        func kept(_ id: String) -> Bool {
            desk.store.item(id)?.audioFile.map { FileManager.default.fileExists(atPath: Paths.audioFile($0).path) } == true
        }
        func age(_ id: String, days: Double) {
            desk.store.update(id) { $0.createdAt = Date().addingTimeInterval(-days * 86_400) }
            desk.controller.sweepAudio()
        }
        let plain = await dictate()
        check("as in 3.0, a recording goes once the text is saved", !kept(plain), "")

        settings[.keepRecordings] = KeepRecordings.week.rawValue
        let week = await dictate()
        check("kept for 7 days when asked", kept(week), "")
        age(week, days: 6)
        let stillThere = kept(week)
        age(week, days: 8)
        check("and gone after them", stillThere && !kept(week), "")
        // T40: "those I correct for 90" holds with this choice too.
        let weekFixed = await dictate()
        desk.controller.saveEdit(weekFixed, text: "Second of four words, corrected.")
        age(weekFixed, days: 30)
        let after30 = kept(weekFixed)
        age(weekFixed, days: 91)
        check("with 7 days chosen, a corrected one stays 90 days as its title says", after30 && !kept(weekFixed), "")
        check("each choice says how long everything stays", KeepRecordings.week.title.contains("7 days") && KeepRecordings.week.title.contains("90")
            && KeepRecordings.corrected.title.contains("90 days") && KeepRecordings.corrected.title.contains("1 day"), "")

        settings[.keepRecordings] = KeepRecordings.corrected.rawValue
        let fixed = await dictate()
        check("kept for a day in case it is corrected", kept(fixed), "")
        desk.controller.saveEdit(fixed, text: "Third of four words, corrected.")
        age(fixed, days: 30)
        let corrected = kept(fixed)
        age(fixed, days: 91)
        check("a corrected one stays 90 days, then goes", corrected && !kept(fixed), "")
        settings.reset(.keepRecordings)
    }

    // MARK: Commands that only read

    /// T31: `--replay`, `--verdicts` and `--trials` change nothing.
    private static func readOnly(_ model: AppModel, _ check: Check) async {
        guard let desk = try? DictationTests.Desk(model) else { return check("a desk for commands", false, "") }
        desk.hears(["nobody may change this"])
        await desk.dictate()
        await desk.settle()
        let id = desk.store.items.first?.id ?? ""
        ScreensCommand.lock(desk.store)
        let saved = desk.store.update(id) { $0.cleanText = "Changed by a command." }
        ScreensCommand.unlock(desk.store)
        try? desk.store.reload()
        check("a command that only reads cannot write the history: SQLite refuses", !saved && desk.store.item(id)?.cleanText == nil, "")
        check("and afterwards it can be written again", desk.store.update(id) { $0.pasted = true }, "")

        let meeting = SelfTest.sampleMeeting(model)
        model.store.updateMeeting(meeting) { $0.details.notesStale = true }
        let was = (model.models.polish, model.store.meeting(meeting)?.details.notes, AppModel.readsOnly)
        model.models.polish = .ready
        AppModel.readsOnly = true
        await model.meetings.refreshStaleNotes()
        // A service of its own: the shared one may have a backup waiting from another section.
        let service = BackupService(store: desk.store, settings: model.settings)
        let enabled = model.settings.backupsEnabled
        model.settings.backupsEnabled = true
        service.scheduleSoon()
        let waits = service.isScheduled
        AppModel.readsOnly = was.2
        service.scheduleSoon()
        let would = service.isScheduled
        service.cancelScheduled()
        model.settings.backupsEnabled = enabled
        model.models.polish = was.0
        let after = model.store.meeting(meeting)
        check("loading the cleanup model for a replay starts no notes and no backup",
            after?.details.notesStale == true && after?.details.notes == was.1 && !waits && would,
            "stale \(after?.details.notesStale == true), notes kept \(after?.details.notes == was.1), waits \(waits), would \(would)")
        model.store.deleteMeeting(meeting)
    }

    // MARK: Home

    private static func home(_ check: Check) {
        let samples = HomeStatus.samples
        let lines = samples.map { HomeStatus.make($0.facts) }
        check("Home says it is ready, with the keys, and asks for nothing", lines[0] == HomeStatus(isWell: true, text: "Ready. Hold Left \u{2303}\u{2325} and talk."), lines[0].text)
        let troubles = Array(lines.dropFirst())
        check("everything else on that line is one sentence, with one way to mend it or something on its way",
            troubles.allSatisfy { !$0.isWell && !$0.text.isEmpty && ($0.action != nil) != $0.isBusy && ($0.progress == nil || $0.action == nil) && $0.more.isEmpty }
                && Set(troubles.map { "\($0.text) \(String(describing: $0.action))" }).count == troubles.count, "")
        // Everything wrong at once, then one thing less each time: the line says the first that is left, and how many wait behind it.
        var all = samples[0].facts
        (all.isRecording, all.isMicrophoneDown, all.microphone, all.mayPaste, all.speech, all.cleanup) = (true, true, .refused, false, .failed("x"), .notDownloaded)
        (all.hasNoCopy, all.unreadable, all.backupProblem, all.callProblem) = (true, 1, "No room.", "No sound from the call.")
        let mends: [(inout HomeStatus.Facts) -> Void] = [
            { _ in }, { $0.isMicrophoneDown = false }, { $0.callProblem = nil }, { $0.microphone = .allowed }, { $0.speech = .ready }, { $0.mayPaste = true }, { $0.cleanup = .ready },
            { $0.hasNoCopy = false }, { $0.backupProblem = nil }, { $0.unreadable = 0 },
        ]
        var said: [String] = []
        var counts: [String?] = []
        for mend in mends {
            mend(&all)
            said.append(HomeStatus.make(all).text)
            counts.append(HomeStatus.make(all).moreWords)
        }
        let order = [
            "Your microphone stopped. Your side is not being recorded.", "No sound from the call.", "Sotto cannot hear you until the microphone is allowed.",
            "The speech model did not load.", "Text is only copied, not pasted, until Accessibility is allowed. Until then, hold Left \u{2303}\u{2325} and talk.", "Hold Left \u{2303}\u{2325} and talk. Cleanup is off until its model is downloaded (3 GB).",
            "No copy of your older history could be written, so edits to notes are lost when you quit.", "The last backup failed: No room.",
            "1 dictation cannot be read with the current key.", "Ready. Hold Left \u{2303}\u{2325} and talk.",
        ]
        check("of several things wrong Home names the first, and the next once that is mended", said == order, said.enumerated().first { $0.element != order[$0.offset] }?.element ?? "")
        // V74: a second problem is never hidden behind the first.
        check("and says how many more there are, down to none",
            counts == ["and 8 more", "and 7 more", "and 6 more", "and 5 more", "and 4 more", "and 3 more", "and 2 more", "and 1 more", nil, nil], "\(counts)")
        var lasting = samples[0].facts
        (lasting.unreadable, lasting.backupProblem) = (3, "No room.")
        check("a backup that failed is named before dictations that may never be readable again",
            HomeStatus.make(lasting).text.hasPrefix("The last backup failed") && HomeStatus.make(lasting).more == ["3 dictations cannot be read with the current key."], "")
        // V56: nothing that is wrong takes Captions and New Meeting away.
        let spokenLines = samples.map { sample -> String in
            let window = SelfTest.stage(AnyView(HomeStatusLine(status: HomeStatus.make(sample.facts)) { Button("Captions") {}; Button("New Meeting") {} }), size: NSSize(width: 560, height: 80))
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            var asked: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier), kAXWindowsAttribute as CFString, &asked)
            _ = PracticeDriver.spoken(in: window)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let spoken = PracticeDriver.spoken(in: window)
            window.orderOut(nil)
            return spoken
        }
        let without = zip(samples, spokenLines).filter { !$0.1.contains("Captions") || !$0.1.contains("New Meeting") }.map(\.0.name)
        check("Captions and New Meeting stand on Home's first line whatever it says", without.isEmpty, without.joined(separator: " "))
        // V22: seven rows show, and what is due today is among them.
        func row(_ id: Int, _ ahead: Int?) -> HomeTask { HomeTask(id: "\(id)", text: "", ahead: ahead) }
        let shown = HomeWords.inOrder((22...29).map { row($0, -$0) } + [row(1, nil), row(2, 3), row(3, 0), row(4, -2), row(5, 1), row(6, -7), row(7, nil)]).map(\.id)
        check("on Home today comes first, then this week's late ones, the days to come, what has no day, and last what is late for longer",
            shown == ["3", "4", "6", "5", "2", "1", "7", "22", "23", "24", "25", "26", "27", "28", "29"], shown.joined(separator: " "))
        // V78, and the sentence when only older ones or maybes are left.
        check("the heading always has a way to the owner's page, and a link that names a fold opens it",
            HomeWords.link(open: 3, maybe: 0, most: 7).words == "Your page" && HomeWords.link(open: 3, maybe: 2, most: 7).fold == .maybe
                && HomeWords.link(open: 0, maybe: 0, older: 9, most: 7).fold == .older && HomeWords.link(open: 9, maybe: 2, most: 7).fold == nil, "")
        check("an empty list does not say nothing is to do while older ones or maybes wait",
            HomeWords.nothing(maybe: 0, older: 0) == "Nothing to do." && HomeWords.nothing(maybe: 2, older: 0) == "Nothing certain to do. 2 are under Maybe." && HomeWords.nothing(maybe: 1, older: 0) == "Nothing certain to do. 1 is under Maybe."
                && HomeWords.nothing(maybe: 2, older: 9) == "Nothing certain to do. 2 are under Maybe." && HomeWords.nothing(maybe: 0, older: 9) == "Nothing new to do. 9 are under Older." && HomeWords.nothing(maybe: 0, older: 1) == "Nothing new to do. 1 is under Older.", "")
        // 4.2: the four numbers of 3.0 on cards, and the chart of the last 14 days.
        var counted = Store.Stats()
        (counted.dictations, counted.words, counted.speakingSeconds) = (46, 1_204_388, 3_600)
        let numbers = HomeNumbers.entries(counted)
        check("Home's numbers are words, dictations, time speaking and time saved against typing, and a long time is said in hours",
            numbers.map(\.label) == ["Words dictated", "Dictations", "Time speaking", "Saved vs typing"] && numbers[0].value == 1_204_388.formatted() && numbers[1].value == "46"
                && numbers[2].value == "1 h 00 min" && numbers[3].value == "\(501.formatted()) h" && HomeNumbers.length(36) == "36 sec" && HomeNumbers.length(1_740) == "29 min"
                && HomeNumbers.length(3_900) == "1 h 05 min" && HomeNumbers.length(35_940) == "9 h 59 min" && HomeNumbers.length(36_000) == "10 h" && HomeNumbers.length(763_200) == "212 h",
            numbers.map(\.value).joined(separator: " "))
        let heights = numbers.map { NSHostingView(rootView: HomeNumberTile(entry: $0).frame(width: 130)).fittingSize.height }
        check("the four cards are equally tall whatever their signs measure", Set(heights.map { ($0 * 2).rounded() }).count == 1 && heights[0] > 60, heights.map { "\($0)" }.joined(separator: " "))
        let calendar = Calendar.current
        let lastDay = calendar.startOfDay(for: Date())
        let fortnight = (0..<14).map { HomeDay(day: calendar.date(byAdding: .day, value: $0 - 13, to: lastDay)!, words: $0 == 13 ? 1 : $0 * 100) }
        let dated = HomeDays.dated(fortnight.map(\.day))
        check("every second day of the chart has its date, and today is one of them", dated.count == 7 && dated.last == lastDay && dated.first == fortnight[1].day, "\(dated.count)")
        check("pointing at a bar tells the day and its words",
            HomeDays.words(fortnight[13], now: lastDay.addingTimeInterval(3_600)) == "Today: 1 word"
                && HomeDays.words(fortnight[9], now: lastDay) == "\(fortnight[9].day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())): 900 words"
                && HomeDays.day(at: fortnight[9].day.addingTimeInterval(50_000), in: fortnight) == fortnight[9] && HomeDays.day(at: lastDay.addingTimeInterval(90_000), in: fortnight) == nil, "")
        check("a fortnight without a word has no chart, and one word brings it",
            !HomeNumbers.hasChart(fortnight.map { HomeDay(day: $0.day, words: 0) }) && HomeNumbers.hasChart(fortnight) && !HomeNumbers.hasChart([]), "")
        check("the numbers have a switch of their own that came with 4.1 and stands on Quiet Home",
            Feature.homeNumbers.isOnByDefault && Review.since4.contains(Feature.homeNumbers.id) && Review.newest.contains(Feature.homeNumbers.id)
                && Review.needs(.homeNumbers, isOn: { $0 != .quietHome })?.switches == [.quietHome], "")
        // 4.2 has no new switch: its part of the page is a short list with nothing to press.
        let long = Review.changes.filter { $0.line.wordCount > 30 || $0.how.wordCount > 14 || $0.title.wordCount > 7 }.map(\.title)
        check("What's new in 4.2 is a short list: what changed and how to try it, each in a sentence or two",
            Review.version == "4.2" && (6...10).contains(Review.changes.count) && long.isEmpty && Set(Review.changes.map(\.title)).count == Review.changes.count
                && Review.changes.allSatisfy { !$0.how.isEmpty && !$0.line.isEmpty },
            "\(Review.changes.count) rows\(long.isEmpty ? "" : ", too long: " + long.joined(separator: " / "))")
        check("a new build of the same version does not open What's new again", !Review.opensItself(Review.version, seen: ["4.0", Review.version]), "")
        // V77: the next meeting of the calendar, only while it is still today.
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        func meeting(_ hours: Double) -> CalendarMeeting { CalendarMeeting(id: "c", title: "Budget review", people: ["Priya", "Marek"], start: noon.addingTimeInterval(hours * 3600), hasCallLink: false) }
        check("Home names the next meeting of today, and not tomorrow's or one that began",
            HomeQuiet.today(meeting(2), now: noon) != nil && HomeQuiet.today(meeting(13), now: noon) == nil && HomeQuiet.today(meeting(-1), now: noon) == nil && HomeQuiet.today(nil, now: noon) == nil
                && HomeWords.next("Budget review", at: "2:00 PM", with: ["Priya", "Marek"]) == "Next: Budget review at 2:00 PM, with Priya and Marek"
                && HomeWords.next(" ", at: "2:00 PM", with: []) == "Next: a meeting at 2:00 PM", "")
        // V51: a switch that shows on a screen another switch brings says so, and Try It brings both.
        let none: Set<String> = [], home: Set<String> = [Feature.newHome.id]
        check("Quiet Home and the to-do list say which switch they stand on while it is off",
            Review.needs(.quietHome, isOn: { _ in true }) == nil && Review.needs(.quietHome, isOn: { none.contains($0.id) })?.line == "Needs Home you can act on."
                && Review.needs(.todoList, isOn: { home.contains($0.id) })?.line == "On Home it needs Quiet Home. Your page has it either way."
                && Review.needs(.todoList, isOn: { none.contains($0.id) })?.switches == [.newHome, .quietHome] && Review.needs(.blindChoice, isOn: { _ in false }) == nil, "")
        var off = samples[0].facts
        (off.wantsPaste, off.mayPaste, off.wantsCleanup, off.cleanup) = (false, false, false, .notDownloaded)
        check("what the owner switched off is not a problem", HomeStatus.make(off).isWell, HomeStatus.make(off).text)
        check("a meeting on Home says who was there, and stops counting at two names",
            HomeWords.ended("20 minutes ago", with: []) == "Ended 20 minutes ago" && HomeWords.ended("20 minutes ago", with: ["Priya"]) == "Ended 20 minutes ago, with Priya"
                && HomeWords.ended("20 minutes ago", with: ["Priya", "Marek"]) == "Ended 20 minutes ago, with Priya and Marek"
                && HomeWords.ended("20 minutes ago", with: ["Priya", "Marek", "A", "B", "C", " "]) == "Ended 20 minutes ago, with Priya, Marek and 3 more", "")
        check("the link beside Yours to do counts what is open, and only then what may be a task",
            HomeWords.link(open: 12, maybe: 3, most: 7).words == "All 12" && HomeWords.link(open: 7, maybe: 3, most: 7).words == "3 maybe"
                && HomeWords.link(open: 2, maybe: 0, older: 5, most: 7).words == "5 older", "")
        check("lengths and days are written one way",
            formatLength(36) == "36 sec" && formatLength(29 * 60 + 10) == "29 min" && formatLength(40 * 60 + 59 * 60 + 40) == "1 h 40 min" && formatLength(3_900) == "1 h 05 min"
                && formatLength(61) == "1 min" && shortDate(Date(timeIntervalSince1970: 1_798_500_000), now: Date(timeIntervalSince1970: 1_798_500_000 - 400 * 86_400)).contains(", 20"), "")
    }

    // MARK: Sidebar

    private static func sidebar(_ model: AppModel, _ check: Check) {
        let navigation = DashboardWindow.shared.navigation
        let (tab, hint) = (navigation.tab, navigation.hint)
        navigation.open("history", hint: "Press Command-C.")
        check("a hint is shown on the page it was opened for", navigation.tab == .history && navigation.hint == "Press Command-C.", "")
        navigation.tab = .home
        check("and leaves with that page", navigation.hint == nil, "")
        check("What's new, Tests and Quality have a place to go back to", DashboardNavigation.about.hasPrefix("settings:") && Feature.shortSidebar.opens == DashboardNavigation.about, "")
        check("the six pages keep their names and their order", DashboardTab.main.map(\.title) == ["Home", "Search", "Meetings", "History", "Directory", "Settings"], "")
        let settings = model.settings
        navigation.tab = .quality
        check("while Quality is open the sidebar marks Settings, where it is opened from", navigation.marked(settings) == .settings && navigation.isUnderSettings(settings), "")
        navigation.tab = .history
        check("and every other page marks itself", DashboardTab.main.allSatisfy { navigation.tab = $0; return navigation.marked(settings) == $0 }, "")
        settings.setOn(.shortSidebar, false)
        navigation.tab = .quality
        check("with the switch off Quality has its own row, as in 4.0", navigation.marked(settings) == .quality, "")
        settings.setOn(.shortSidebar, true)
        navigation.meeting = MeetingPlace(id: "none")
        navigation.tab = .search
        check("a meeting opened on top of a page closes when another page is chosen", navigation.meeting == nil, "")
        (navigation.tab, navigation.hint) = (tab, hint)
    }

    // MARK: Menus

    private static func menus(_ model: AppModel, _ check: Check) {
        let settings = model.settings
        let menus = DashboardMenus.shared
        let navigation = DashboardWindow.shared.navigation
        settings.setOn(.menus, true)
        menus.install()
        menus.install()
        let keys = menus.items.filter { !$0.keyEquivalent.isEmpty }.map { ($0.keyEquivalentModifierMask.contains(.shift) ? "shift-" : "") + $0.keyEquivalent }
        let wanted = ["1", "2", "3", "4", "5", "6", ",", "n", "e", "f", "shift-f"]
        check("the keys are in real menus, each once", keys.sorted() == wanted.sorted(), keys.joined(separator: " "))
        check("every menu item says what it does and has somebody to do it", menus.items.allSatisfy { !$0.title.isEmpty && $0.target != nil && $0.action != nil }, "")
        let tab = navigation.tab
        for (index, wanted) in DashboardTab.main.enumerated() {
            guard let item = menus.items.first(where: { $0.keyEquivalent == "\(index + 1)" }) else { continue }
            if let action = item.action { _ = (item.target as? NSObject)?.perform(action, with: item) }
            if navigation.tab != wanted { check("Command-\(index + 1) opens \(wanted.title)", false, navigation.tab.title) }
        }
        check("Command-1 to 6 open the six tabs in order", navigation.tab == .settings, "")
        menus.openSettings()
        navigation.tab = .home
        menus.correct()
        check("Command-E goes to History and asks for the correction", navigation.tab == .history && navigation.correctRequests > 0, "")
        // T38: with a sheet open, where something is being typed, the keys do nothing.
        menus.isSheetOpen = { true }
        let asked = navigation.correctRequests
        // Only the items that do something: a menu's title would open the menu and wait.
        let own = menus.items.filter { $0.target === menus }
        for item in own { if let action = item.action { _ = menus.perform(action, with: item) } }
        check("with a sheet open no key changes the tab or opens anything",
            own.count >= 11 && navigation.tab == .history && navigation.correctRequests == asked && !navigation.planningMeeting
                && own.allSatisfy { !menus.validateMenuItem($0) }, navigation.tab.title)
        menus.isSheetOpen = { false }
        check("and without one they work again", own.allSatisfy { menus.validateMenuItem($0) }, "")
        navigation.open("settings:keep")
        check("a link opens the right row of Settings", navigation.tab == .settings && navigation.settingsTarget == "keep", "")
        navigation.settingsTarget = nil
        navigation.tab = tab
        settings.setOn(.menus, false)
        menus.install()
        check("with the switch off the menus are as before", menus.items.isEmpty, "\(menus.items.count)")
        settings.setOn(.menus, true)
        menus.install()
    }
}
