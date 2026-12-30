import AppKit
import AVFoundation
import Foundation

/// `--selftest --only press`: the first second of a dictation, where Return
/// goes, and what is said before there is a speech model. The microphones and
/// the app are made up, and nothing sounds or is really pasted.
@MainActor
enum PressTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let settings = model.settings
        let saved = (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled)
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = (false, false, false, false, false)
        defer {
            (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = saved
            OutputService.outlet = OutputService.system
            LastPaste.now = nil
        }
        await slowMicrophone(model, check)
        await startSound(model, check)
        await secondTry(model, check)
        await otherField(model, check)
        await severalLines(model, check)
        await terminal(check)
        await beforeTheModel(model, check)
        await brokenDownload(model, check)
    }

    // MARK: The microphone

    /// Keeps the main thread busy while it opens, and delivers a moment later, as a headset does.
    final class SlowMicrophone: DictationMicrophone {
        var access: AVAuthorizationStatus { .authorized }
        var usedChosenMicrophone = true
        var onLevel: ((MicSound) -> Void)?
        /// Seconds until it is open, and from there to the first samples.
        var opening = 0.0, silent = 0.0
        private var from = Date.distantFuture
        private var writer: AudioJournalWriter?

        func start(writer: AudioJournalWriter?, microphone: String) throws {
            self.writer = writer
            Thread.sleep(forTimeInterval: opening)
            from = Date().addingTimeInterval(silent)
            let mine = from
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((self?.silent ?? 0) * 1e9))
                while let self, self.from == mine {
                    self.onLevel?(MicSound(level: 0.6, seconds: 0.05))
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            }
        }

        func stop() -> [Float] {
            let samples = [Float](repeating: 0.1, count: max(0, Int(Date().timeIntervalSince(from) * 16_000)))
            from = .distantFuture
            try? writer?.append(samples)
            writer?.close()
            writer = nil
            return samples
        }
    }

    private static func slowMicrophone(_ model: AppModel, _ check: SafetyTests.Check) async {
        let mic = SlowMicrophone()
        mic.opening = 0.8
        guard let desk = try? DictationTests.Desk(model, recorder: mic) else { return check("a dictation desk", false, "") }
        var said: [String] = []
        let watch = desk.controller.$phase.sink { if case .notice(let text) = $0 { said.append(text) } }
        defer { watch.cancel() }
        /// The key goes down and comes up at these moments. Sotto hears of both once it has time.
        func press(for seconds: Double, twice: Bool = false) async {
            said = []
            let down = Date()
            desk.controller.hotkeyDown(at: down)
            await DictationTests.pause(max(0, seconds - Date().timeIntervalSince(down)))
            desk.controller.hotkeyUp(at: down.addingTimeInterval(seconds))
            await DictationTests.pause(0.5)
            await desk.settle()
        }
        desk.hears(["yes, do it", "and this"])
        await press(for: 1)
        check("a microphone that opens after 0.8 s: a press of one second is a dictation", desk.pasted.map(\.text) == ["yes, do it"], "\(desk.store.items.count) saved, \(said)")
        let first = desk.store.items.first.flatMap { desk.store.runs[$0.id]?.ms?["first"] } ?? 0
        check("how long the microphone took is saved with it", first >= 800 && first < 3_000, "\(first) ms")
        await press(for: 0.5)
        check("a press that was over before it opened says so", said.contains(PillWords.wasOpening) && desk.store.items.count == 1, "\(said)")
        await press(for: 0.15)
        check("a tap stays a tap, however long the microphone takes", desk.store.items.count == 1 && desk.pasted.count == 1 && said.isEmpty && !desk.controller.isRecording, "\(said)")

        // The headset delivers just before the key comes up.
        (mic.opening, mic.silent) = (0, 1)
        await press(for: 1.05)
        check("a microphone that came too late is not said to give no sound", said.contains(PillWords.wasOpening) && desk.store.items.count == 1, "\(said)")

        // It has not delivered at all when the key comes up.
        await press(for: 0.5)
        check("nor is one that had not begun when a short press was over", said.contains(PillWords.wasOpening) && desk.store.items.count == 1, "\(said)")

        // Control and Option begin a recording, and V comes 0.2 s later, while the microphone still opens.
        (mic.opening, mic.silent) = (1.2, 0)
        await DictationTests.wait(6) { desk.controller.phase == .idle }
        let down = Date()
        desk.controller.hotkeyDown(.modifiers, at: down)
        desk.controller.pasteLast(at: down.addingTimeInterval(0.2))
        let isDropped = !desk.controller.isRecording
        desk.controller.triggerReleased(.modifiers)
        await DictationTests.wait(3) { desk.pasted.count == 2 }
        check("Paste Last works however long the microphone takes", isDropped && desk.pasted.map(\.text) == ["yes, do it", "yes, do it"], "\(desk.pasted.map(\.text))")
        if desk.controller.isRecording { desk.controller.discard() }

        let now = Date()
        check("a key counts from when it was pressed", abs(KeyTime.date(uptime: 100, now: now, clock: 100.8).timeIntervalSince(now) + 0.8) < 0.001, "")
        check("and a time that cannot be true counts as now", KeyTime.date(uptime: 100, now: now, clock: 99) == now && KeyTime.date(uptime: 100, now: now, clock: 5_000) == now, "")
    }

    private static func startSound(_ model: AppModel, _ check: SafetyTests.Check) async {
        let mic = SlowMicrophone()
        guard let desk = try? DictationTests.Desk(model, recorder: mic) else { return check("a dictation desk", false, "") }
        model.settings.playSounds = true
        defer { model.settings.playSounds = false }
        desk.hears(["one", "two"])
        func played() -> Bool { PillSounds.played.contains(.start) }
        mic.silent = 1.5
        PillSounds.played = []
        desk.controller.hotkeyDown()
        await DictationTests.pause(0.9)
        let early = played()
        await DictationTests.wait(3) { played() }
        let late = played()
        desk.controller.hotkeyUp()
        await desk.settle()
        check("the start sound waits for the first samples", !early && late, "early \(early), late \(late)")
        mic.silent = 0
        PillSounds.played = []
        let began = Date()
        desk.controller.hotkeyDown()
        await DictationTests.wait(3) { played() }
        let after = Date().timeIntervalSince(began)
        desk.controller.hotkeyUp()
        await desk.settle()
        check("with a quick microphone it comes after 0.3 s, once, as before", after >= 0.28 && PillSounds.played.filter { $0 == .start }.count == 1, String(format: "%.2f s", after))
        mic.silent = 5
        PillSounds.played = []
        await desk.dictate(holding: 0.6)
        await desk.settle()
        check("nothing arrived, so there was no start sound", !played(), "")
    }

    // MARK: A quiet voice

    /// Half a second of tone at a time over the noise of a room, in decibels.
    private static func voice(_ level: Double, over room: Double) -> [Float] {
        var random = QuietBench.Seeded(state: 3)
        let (loud, quiet) = (Float(pow(10, level / 20)) * 1.414, Float(pow(10, room / 20)))
        return (0..<48_000).map { index in
            let isOn = (index / 8_000) % 2 == 1
            return random.noise() * quiet + (isOn ? sin(Float(index) * 0.1) * loud : 0)
        }
    }

    private static func secondTry(_ model: AppModel, _ check: SafetyTests.Check) async {
        check("a voice at -46 dB in a quiet room is one, far below the old line", HearStep.hasVoice(voice(-46, over: -62)) && !QuietBench.isOverOldLine(voice(-46, over: -62)), "")
        check("the room alone is none, at any level", [-70.0, -55, -45].allSatisfy { !HearStep.hasVoice(voice(-120, over: $0)) } && !HearStep.hasVoice([]), "")

        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        model.settings.audioRetention = .forever
        let hear = desk.controller.chain.steps[.hear]
        desk.hears([""])
        await desk.dictate()
        await desk.settle()
        var tried: [HearStep.Way] = []
        HearStep.hearAgain = { way in
            tried.append(way)
            return .init(text: tried.count == 2 ? "said softly" : "")
        }
        defer { HearStep.hearAgain = nil }
        desk.controller.chain.steps[.hear] = hear
        await DictationTests.wait(4) { desk.controller.phase == .idle }
        desk.controller.tryAgain()
        await desk.settle()
        check("Try Again hears in ways that were not tried yet, one after the other",
            tried == HearStep.ways(isAnotherTry: true) && tried.contains(where: \.isOther) && !tried.contains { HearStep.ways(isAnotherTry: false).contains($0) }
                && desk.pasted.map(\.text) == ["said softly"], "\(tried), \(desk.pasted.map(\.text))")
    }

    // MARK: Where Return goes

    /// A field with a name, in a window with a title.
    private final class NamedNode: LandingTests.ViewNode, @unchecked Sendable {
        var name = "", title = ""
        override func string(_ attribute: String) -> String? { attribute == "AXDescription" ? name : super.string(attribute) }
        override func node(_ attribute: String) -> FieldNode? { attribute == "AXWindow" ? CursorTests.FakeNode("AXWindow", nil, ["AXTitle": title]) : nil }
    }

    private static func otherField(_ model: AppModel, _ check: SafetyTests.Check) async {
        let app = LandingTests.App()
        let (first, second) = (app.view, NSTextView(frame: NSRect(x: 0, y: 100, width: 400, height: 80)))
        second.isRichText = false
        app.window.contentView?.addSubview(second)
        guard let desk = try? LandingTests.desk(model, app, app: "com.example.chat") else { return check("a dictation desk", false, "") }
        var said: [String] = []
        let watch = desk.controller.$phase.sink {
            switch $0 {
            case .done(let text), .notice(let text): said.append(text)
            default: break
            }
        }
        defer { watch.cancel() }
        /// Finish and send, with something happening while the text is on its way.
        func finish(_ text: String, in bundleID: String = "com.example.chat", _ then: @escaping @MainActor (inout Draft) -> Void = { _ in }) async -> Bool? {
            desk.controller.chain.steps[.hear] = { draft, _ in
                var draft = draft
                LandingTests.place(&draft, app, bundleID)
                draft.heard = text
                then(&draft)
                return draft
            }
            // A message that is covered too soon comes again.
            await DictationTests.wait(4) { desk.controller.phase == .idle }
            (app.pressed, said) = ([], [])
            OwnPaste.forget()
            desk.controller.hotkeyDown()
            await DictationTests.pause(0.4)
            desk.controller.finishAndSend()
            desk.controller.hotkeyUp()
            await desk.settle()
            await DictationTests.wait(2) { !said.isEmpty }
            return desk.store.items.first.flatMap { desk.store.runs[$0.id]?.sent }
        }
        let stayed = await finish("Stay here.")
        check("Return is pressed in the field of key down", stayed == true && app.pressed == [.paste, .return] && first.string == "Stay here.", "\(app.pressed), \(said)")
        let moved = await finish("For the first one.") { _ in app.view = second }
        check("with the keyboard in another field of the window the text goes there, and Return is not pressed",
            moved == false && app.pressed == [.paste] && second.string == "For the first one." && first.string == "Stay here.", "\(app.pressed), \(second.string)")
        check("and the pill says so", said.contains(PillWords.pastedElsewhere), "\(said)")
        app.view = first
        let unknown = await finish("Who knows.") { $0.context.place = nil }
        check("in doubt there is no Return", unknown == false && app.pressed == [.paste] && said.contains("Pasted, not sent"), "\(app.pressed), \(said)")
        // An app on the list of those never looked into, or with secure input on.
        OutputService.outlet.landing?.window = { _ in 7 }
        let blind = await finish("Unseen.") { $0.context.place = FieldPlace(isBlind: true, window: 7) }
        check("where Sotto may not look, Return goes to the same app and window", blind == true && app.pressed == [.paste, .return], "\(app.pressed), \(said)")
        let elsewhere = await finish("Unseen.") { $0.context.place = FieldPlace(isBlind: true, window: 8) }
        check("and not into another window of it", elsewhere == false && app.pressed == [.paste], "\(app.pressed)")
        // The hint in an agent's field, or the title of its window, changes while the owner talks.
        let node = NamedNode(first)
        app.viewNode = node
        func changes(name: String = "message", title: String = "claude code", in bundleID: String) async -> Bool {
            (node.name, node.title) = ("message", "claude code")
            let sent = await finish("Run the tests.", in: bundleID) {
                ($0.context.place, $0.context.windowTitle) = (FieldPlace(node: node, label: "message"), "claude code")
                (node.name, node.title) = (name, title)
            }
            return sent == true && app.pressed == [.paste, .return]
        }
        let (orca, slack, iterm, safari) = ("com.stablyai.orca", "com.tinyspeck.slackmacgap", "com.googlecode.iterm2", "com.apple.Safari")
        let suggested = await changes(name: "add a check for the roof", in: orca)
        check("the hint in an agent's field changes while one talks: Return is pressed", suggested, "\(app.pressed), \(said)")
        let chat = await changes(name: "message to ben", in: slack)
        check("in a chat another name is another person", !chat && app.pressed == [.paste], "\(app.pressed)")
        let topic = await changes(title: "repair the roof", in: iterm)
        check("a terminal renamed after its topic is the same place", topic, "\(app.pressed), \(said)")
        let page = await changes(title: "repair the roof", in: safari)
        check("in a browser it is another page", !page && app.pressed == [.paste], "\(app.pressed)")
        app.viewNode = nil

        // A terminal that draws everything itself names no field, then and now.
        let none = FieldPlace(hasNoField: true, window: 7)
        app.hasNoField = true
        let drawn = await finish("Run the tests.") { $0.context.place = none }
        check("an app that names no field, neither at key down nor at the paste: the app and its window decide", drawn == true && app.pressed == [.paste, .return], "\(app.pressed), \(said)")
        let nextWindow = await finish("Run the tests.") { $0.context.place = FieldPlace(hasNoField: true, window: 8) }
        check("another window of it is doubt", nextWindow == false && app.pressed == [.paste], "\(app.pressed)")
        let gone = await finish("Run the tests.") { $0.context.place = FieldPlace(node: LandingTests.ViewNode(first)) }
        check("a field at key down and none at the paste is doubt", gone == false && app.pressed == [.paste], "\(app.pressed)")
        OutputService.outlet.landing?.isAnswering = { _ in false }
        let silent = await finish("Run the tests.") { $0.context.place = none }
        check("so is an app that does not answer at all", silent == false && !app.pressed.contains(.return), "\(app.pressed)")
        OutputService.outlet.landing?.isAnswering = { _ in true }
        app.hasNoField = false
        let came = await finish("Run the tests.") { $0.context.place = none }
        check("and no field at key down but one at the paste", came == false && app.pressed == [.paste], "\(app.pressed)")
        check("no answer at key down is not the same as no field",
            ContextReader.place(nil, label: nil, isAnswering: false, window: 7) == nil && ContextReader.place(nil, label: nil, isAnswering: true, window: 7) == none
                && ContextReader.place(app.node, label: "chat", isAnswering: true, window: 7) == FieldPlace(node: app.node, label: "chat"), "")
        let renamed = await finish("To Ana.") { $0.context.place = FieldPlace(node: app.node, label: "message to ana") }
        check("a field without its name counts, one with another name does not", renamed == true
            && FieldPlace(node: app.node, label: "message to ana").match(.init(node: app.node, label: "message to ben")) == .other, "\(app.pressed)")
        // A click right after the paste, before the last look.
        OutputService.outlet.landing?.focused = { _ in
            // The watcher of the text before may ask too, and that is no click.
            if app.pressed == [.paste] { app.view = second }
            return app.node
        }
        app.view = first
        await held(model, app, second, check)
        app.view = first
        let clicked = await finish("Quickly.")
        check("a click between the paste and Return stops it", clicked == false && !app.pressed.contains(.return), "\(app.pressed)")

        check("a count or a mark in the title is no other place",
            !FieldPlace.isAnotherTitle("general - Acme", "(3) general - Acme - 1 new item") && !FieldPlace.isAnotherTitle("✳ Fix the tests", "Fix the tests") && !FieldPlace.isAnotherTitle(nil, "general"), "")
        check("another name in it is", FieldPlace.isAnotherTitle("general - Acme", "random - Acme") && FieldPlace.isAnotherTitle("Ana", "Ben"), "")
    }

    /// The step between the last look and the key takes long, on purpose.
    private static func held(_ model: AppModel, _ app: LandingTests.App, _ second: NSTextView, _ check: SafetyTests.Check) async {
        let first = app.view
        var counts = OwnPaste.Counts()
        OwnPaste.counts = { counts }
        defer { OwnPaste.counts = OwnPaste.system }
        /// Asks what has the keyboard, and then something happens before the answer gets through.
        func send(_ then: @escaping @MainActor (_ look: Int) async -> Void) async -> (sent: Bool, looks: Int) {
            (app.view, app.pressed) = (first, [])
            let node = app.node
            var landed = Landed(.read, "Quickly.")
            (landed.field, landed.isSeen, landed.clicks) = (.same, true, counts.clicks)
            var looks = 0
            var outlet = app.outlet
            outlet.focused = { _ in
                let answer = app.node
                looks += 1
                await then(looks)
                return answer
            }
            let sent = await OutputService.send(after: landed, in: .init(processID: 100, field: FieldPlace(node: node)), on: outlet)
            return (sent, looks)
        }
        let late = OutputService.fresh + 0.2
        let click = await send { _ in
            counts.clicks += 1
            app.view = second
        }
        check("a click after the last look, before the key: no Return", !click.sent && app.pressed.isEmpty, "\(app.pressed)")
        let moved = await send { look in
            guard look == 1 else { return }
            app.view = second
            await DictationTests.pause(late)
        }
        check("held up between the look and the key, it looks again and sees the other field", !moved.sent && moved.looks == 2 && app.pressed.isEmpty, "\(moved.looks) looks, \(app.pressed)")
        let key = await send { look in if look == 1 { counts.keys += 1; app.view = second } }
        check("the same after a key", !key.sent && key.looks == 2 && app.pressed.isEmpty, "\(key.looks) looks, \(app.pressed)")
        let always = await send { _ in await DictationTests.pause(late) }
        check("held up every time, it gives up", !always.sent && app.pressed.isEmpty, "\(always.looks) looks, \(app.pressed)")
        let once = await send { look in if look == 1 { await DictationTests.pause(late) } }
        check("held up once, and nothing happened: Return is pressed", once.sent && app.pressed == [.return], "\(once.looks) looks, \(app.pressed)")

        /// The same in an app that names no field.
        func drawn(_ then: @escaping @MainActor (_ look: Int) -> Void) async -> Bool {
            app.pressed = []
            var landed = Landed(.read, "Quickly.")
            (landed.field, landed.isSeen, landed.clicks) = (.same, true, counts.clicks)
            var (looks, window) = (0, 7)
            var outlet = app.outlet
            outlet.window = { _ in window }
            outlet.focused = { _ in
                looks += 1
                let before = counts.keys
                then(looks)
                // A key opened another window of it.
                if counts.keys != before { window = 8 }
                return nil
            }
            return await OutputService.send(after: landed, in: .init(processID: 100, field: FieldPlace(hasNoField: true, window: 7)), on: outlet)
        }
        let plain = await drawn { _ in }
        let clicked = await drawn { _ in counts.clicks += 1 }
        let typed = await drawn { if $0 == 1 { counts.keys += 1 } }
        check("without a field to compare, a click or a key in between still stops Return", plain && !clicked && !typed && app.pressed.isEmpty, "\(plain), \(clicked), \(typed)")
    }

    private static func severalLines(_ model: AppModel, _ check: SafetyTests.Check) async {
        let text = "Three things:\nthe tables\nthe signs"
        for (name, change) in [("two line breaks", "\n\n"), ("none", ""), ("another kind of one", "\r\n")] {
            let node = CursorTests.FakeNode("AXTextArea", "Hi. " + text.replacingOccurrences(of: "\n", with: change) + " Bye.")
            let place = await PastedPlace.find(text, in: .init(node: node, around: .init(kind: .text, before: "Hi. ", start: 4)))
            check("a text of several lines is found where the editor made \(name) of a line break",
                place?.start == 4 && place?.behind == 5 && place?.now()?.fieldIsEmpty == false, "\(place?.start ?? -1), \(place?.behind ?? -1)")
        }
        let bare = CursorTests.FakeNode("AXTextArea", text.replacingOccurrences(of: "\n", with: ""))
        let alone = await PastedPlace.find(text, in: .init(node: bare, around: .init(kind: .text, before: "", start: 0)))
        check("also in a field with nothing else in it", alone?.start == 0 && alone?.behind == 0, "\(alone?.start ?? -1)")
        let other = CursorTests.FakeNode("AXTextArea", "Three things:\nthe tables\nthe boxes")
        let wrong = await PastedPlace.find(text, in: .init(node: other, around: .init(kind: .text, before: "", start: 0)))
        check("other lines are not taken for it", wrong == nil, "")

        // A chat that makes a paragraph of each line.
        let app = LandingTests.App()
        app.changes = { $0.replacingOccurrences(of: "\n", with: "\n\n") }
        guard let desk = try? LandingTests.desk(model, app, app: "com.example.chat") else { return check("a dictation desk", false, "") }
        LandingTests.hears(desk, app, ["three things"], app: "com.example.chat")
        writes(desk, text)
        desk.controller.hotkeyDown()
        await DictationTests.pause(0.4)
        desk.controller.finishAndSend()
        desk.controller.hotkeyUp()
        await desk.settle()
        check("and such a text is sent", app.pressed == [.paste, .return] && app.view.string.contains("tables\n\nthe signs"), "\(app.pressed), \(app.view.string.debugDescription)")
        await takenOut(app, model, check)
    }

    /// Lines come from the cleanup: nobody says a line break.
    private static func writes(_ desk: DictationTests.Desk, _ text: String) {
        desk.controller.chain.steps[.cleanup] = { draft, _ in
            var draft = draft
            draft.cleaned = text
            return draft
        }
    }

    private static func takenOut(_ app: LandingTests.App, _ model: AppModel, _ check: SafetyTests.Check) async {
        app.set("")
        LastPaste.now = nil
        guard let desk = try? LandingTests.desk(model, app, app: "com.example.chat") else { return }
        LandingTests.hears(desk, app, ["for monday"], app: "com.example.chat")
        writes(desk, "For Monday:\nthe tables\nthe signs")
        await desk.dictate()
        await desk.settle()
        let before = app.view.string
        desk.controller.undoPaste()
        await DictationTests.wait(3) { app.view.string.isEmpty }
        check("Undo takes all of its lines out", before == "For Monday:\n\nthe tables\n\nthe signs" && app.view.string.isEmpty, "[\(before)] [\(app.view.string)]")
    }

    /// The hidden field behind a terminal takes the paste and never shows it.
    private static func terminal(_ check: SafetyTests.Check) async {
        let app = LandingTests.App()
        let node = CursorTests.FakeNode("AXTextArea", "")
        node.strings["AXDOMClassList"] = "xterm-helper-textarea"
        app.field = node
        OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: app.outlet)
        // The gap between two pastes is not what is measured.
        await DictationTests.pause(0.35)
        let target = OutputService.Target(processID: 100, field: FieldPlace(node: node))
        var pressed = Date()
        var outlet = app.outlet
        let press = outlet.press
        outlet.press = {
            pressed = Date()
            return press($0)
        }
        let landed = await OutputService.land(in: target, on: outlet, after: .keepDictation, text: { _ in "git status" })
        let took = Date().timeIntervalSince(pressed)
        let looked = node.textRead
        check("in a hidden terminal field nobody waits for a text that cannot appear", landed.landing == .read && looked == 0, String(format: "%.2f s, looked %d times", took, looked))
        let sent = await OutputService.send(after: landed, in: target, on: outlet)
        check("and Return still goes there", sent && app.pressed == [.paste, .return], "\(app.pressed)")
    }

    // MARK: Before there is a speech model

    private static func beforeTheModel(_ model: AppModel, _ check: SafetyTests.Check) async {
        let mic = SlowMicrophone()
        guard let desk = try? DictationTests.Desk(model, recorder: mic) else { return check("a dictation desk", false, "") }
        let limit = DictationController.waitsForDownload
        DictationController.waitsForDownload = 0.3
        defer { DictationController.waitsForDownload = limit }
        var said: [String] = []
        let watch = desk.controller.$phase.sink {
            switch $0 {
            case .done(let text), .notice(let text): said.append(text)
            default: break
            }
        }
        defer { watch.cancel() }
        let hear = desk.controller.chain.steps[.hear]
        desk.controller.chain.steps[.hear] = { draft, _ in
            var draft = draft
            (draft.problem, draft.isModelMissing) = (SottoError.modelNotReady.localizedDescription, true)
            return draft
        }
        desk.models.speech = .downloading(0.2)
        for _ in 0..<2 {
            await desk.dictate(holding: 0.6)
            await desk.settle()
        }
        let waiting = desk.store.items.map(\.status)
        await DictationTests.wait(4) { said.contains(PillWords.waitsForModel) }
        desk.controller.sweepAudio()
        let sounds = desk.store.items.filter { item in item.audioFile.map { FileManager.default.fileExists(atPath: Paths.audioFile($0).path) } == true }.count
        check("what is said while the speech model downloads is kept and not called failed",
            waiting == [.transcribing, .transcribing] && sounds == 2 && said.contains(PillWords.waitsForModel) && !said.contains { $0.contains("failed") }, "\(waiting), \(said)")
        desk.controller.chain.steps[.hear] = hear
        desk.hears(["one", "two"])
        desk.models.speech = .ready
        let isWaiting = desk.controller.isWaitingForModel
        await desk.controller.recoverUnfinished()
        await desk.settle()
        check("once the model is there it is written out by itself, and pasted nowhere",
            isWaiting && !desk.controller.isWaitingForModel && Set(desk.store.items.map(\.rawText)) == ["one", "two"] && desk.store.items.allSatisfy { $0.status == .done && !$0.recovered } && desk.pasted.isEmpty,
            "\(desk.store.items.map(\.status))")
        await DictationTests.wait(4) { said.contains("2 earlier dictations are in History now") }
        check("and the pill says where", said.contains("2 earlier dictations are in History now"), "\(said)")

        // One in which the model finds no words.
        desk.controller.chain.steps[.hear] = { draft, _ in
            var draft = draft
            (draft.problem, draft.isModelMissing) = (SottoError.modelNotReady.localizedDescription, true)
            return draft
        }
        desk.models.speech = .downloading(0.2)
        await desk.dictate(holding: 0.6)
        await desk.settle()
        desk.hears([""])
        desk.models.speech = .ready
        await desk.controller.recoverUnfinished()
        let empty = "Nothing was heard in an earlier dictation. Its audio is in History"
        await DictationTests.wait(6) { said.contains(empty) }
        check("one that turned out empty is not forgotten in silence", said.contains(empty) && !desk.controller.isWaitingForModel, "\(said)")
    }

    private static func brokenDownload(_ model: AppModel, _ check: SafetyTests.Check) async {
        let (own, waits) = (model.speechModels, AppModel.speechWaits)
        let (speech, name, next) = (model.models.speech, model.models.speechName, model.models.nextSpeech)
        defer {
            (model.speechModels, AppModel.speechWaits, model.triesSpeechModelAgain) = (own, waits, false)
            (model.models.speech, model.models.speechName, model.models.nextSpeech) = (speech, name, next)
        }
        var tries = 0
        model.speechModels = (isThere: { _ in false }, use: { _, _ in
            tries += 1
            if tries < 3 { throw SottoError.message("The network connection was lost.") }
        })
        AppModel.speechWaits = [0.1]
        model.triesSpeechModelAgain = true
        model.models.speech = .notDownloaded
        await model.loadSpeechModel()
        var isBroken = false
        if case .failed = model.models.speech { isBroken = true }
        await DictationTests.wait(5) { model.models.speech == .ready }
        check("a broken download of the speech model is tried again until it works", isBroken && tries == 3 && model.models.speech == .ready, "\(tries) tries")

        tries = 0
        AppModel.speechWaits = [600]
        model.models.speech = .notDownloaded
        await model.loadSpeechModel()
        await model.retrySpeechModel(isOnlineAgain: false)
        let quiet = tries
        await model.retrySpeechModel(isOnlineAgain: true)
        check("and at once when the network is back", quiet == 1 && tries == 2, "\(quiet), \(tries)")
    }
}
