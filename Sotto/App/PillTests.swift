import AVFoundation
import AppKit
import Foundation
import SwiftUI

/// `--selftest --only pill`. Needs nothing from other sections, and leaves
/// the settings and the store as it found them.
@MainActor
enum PillTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let settings = model.settings
        let saved = (
            settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled,
            settings.cleanupEnabled, settings.autoPaste)
        let features = Feature.pillFeatures.map { ($0, settings.isOn($0)) }
        let (asks, handsFreeAsks, handsFreeStops) = (DictationController.asksAfter, DictationController.handsFreeAsks, DictationController.handsFreeStops)
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled) = (false, false, false, false)
        defer {
            (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled,
                settings.cleanupEnabled, settings.autoPaste) = saved
            features.forEach { settings.setOn($0.0, $0.1) }
            (DictationController.asksAfter, DictationController.handsFreeAsks, DictationController.handsFreeStops) = (asks, handsFreeAsks, handsFreeStops)
            OutputService.outlet = OutputService.system
        }
        faces(check)
        words(check)
        looks(check)
        placing(check)
        microphones(check)
        await recorder(check)
        await deadMicrophones(check)
        await soundWatch(check)
        await trueLines(model, check)
        await offers(model, check)
        await heldNote(model, check)
        await inPlace(model, check)
        order(model, check)
        await changing(model, check)
        await arming(model, check)
        await endings(model, check)
        await escape(model, check)
        await cancelling(model, check)
        await early(model, check)
        await short(model, check)
        await handsFree(model, check)
        await sounds(model, check)
        await panel(model, check)
        menu(model, check)
        agreement(check)
        await live(model, check)
        editChecks(check)
        await editing(model, check)
        await notes(model, check)
    }

    // MARK: Made-up parts

    /// A microphone that delivers what the test tells it to.
    class Mic: DictationMicrophone {
        var access: AVAuthorizationStatus { .authorized }
        var usedChosenMicrophone = true
        var onLevel: ((MicSound) -> Void)?
        /// How much sound it hands over at the end. Nil: as long as it was open.
        var seconds: Double?
        var isLoud = true
        /// Exactly this many samples, also none.
        var exact: Int?
        private var started = Date()
        private var writer: AudioJournalWriter?

        func start(writer: AudioJournalWriter?, microphone: String) throws {
            self.writer = writer
            started = Date()
        }

        func stop() -> [Float] {
            let length = seconds ?? max(0.5, Date().timeIntervalSince(started))
            let samples = (0..<(exact ?? Int(length * 16_000))).map { isLoud ? Float(sin(Double($0) * 0.1)) * 0.3 : 0 }
            try? writer?.append(samples)
            writer?.close()
            writer = nil
            return samples
        }

        func emit(_ level: Float) { onLevel?(MicSound(level: level)) }
    }

    @MainActor
    final class Desk {
        let store: Store
        let controller: DictationController
        let models = ModelStatus()
        let mic: Mic
        let pill: PillModel
        var pasted: [String] = []
        var clipboard = ""
        var said: [String] = []
        var canPaste = true

        let file = Paths.root.appendingPathComponent("pill-\(UUID().uuidString).sqlite")

        init(_ model: AppModel, mic: Mic = Mic()) throws {
            self.mic = mic
            store = try Store(vault: model.vault, url: file)
            controller = DictationController(
                store: store, vault: model.vault, settings: model.settings, models: models, transcriber: model.transcriber,
                cleaner: model.cleaner, backups: BackupService(store: store, settings: model.settings),
                permissions: model.permissions, voices: model.voices, recorder: mic)
            models.speech = .ready
            pill = PillModel(controller: controller, settings: model.settings)
            pill.announce = { [weak self] in self?.said.append($0) }
            OutputService.outlet = .init(
                canPaste: { [weak self] in self?.canPaste ?? false }, copy: { [weak self] in self?.clipboard = $0 },
                paste: { [weak self] in
                    guard let self else { return false }
                    self.pasted.append(self.clipboard)
                    return true
                })
        }

        func hears(_ text: String, after seconds: Double = 0.02) {
            controller.chain.steps[.hear] = { draft, _ in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                var draft = draft
                draft.heard = text
                return draft
            }
        }

        func dictate(holding seconds: Double = 0.4) async {
            controller.hotkeyDown()
            mic.emit(mic.isLoud ? 0.6 : 0)
            await pause(seconds)
            controller.hotkeyUp()
        }

        func settle() async { await wait { !self.controller.isBusy } }
        /// What the pill shows right now.
        var face: PillFace {
            pill.update()
            return pill.face
        }
    }

    static func pause(_ seconds: Double) async { await DictationTests.pause(seconds) }
    @discardableResult
    static func wait(_ limit: Double = 10, _ done: () -> Bool) async -> Bool { await DictationTests.wait(limit, done) }

    private static func only(_ settings: AppSettings, _ on: [Feature]) {
        Feature.pillFeatures.forEach { settings.setOn($0, on.contains($0)) }
    }

    private static func allOn(_ settings: AppSettings, except off: [Feature] = []) {
        Feature.pillFeatures.forEach { settings.setOn($0, !off.contains($0)) }
    }

    // MARK: What shows

    private static func cleaningUp(since: Date?) -> PillInputs {
        var input = PillInputs(phase: .polishing)
        input.signals.asHeardSince = since
        return input
    }

    /// A microphone that opened at `from` and delivers a quiet buffer a tenth
    /// of a second from `first` until `last`, with a voice at `voice`.
    private static func sound(from: Date, first: Double = 0, until last: Double, voice: Double? = nil) -> SoundWatch {
        var watch = SoundWatch(openedAt: from)
        for step in stride(from: first, through: last, by: 0.1) {
            let isLoud = voice.map { step >= $0 && step < $0 + 0.3 } ?? false
            watch.take(MicSound(at: from.addingTimeInterval(step), seconds: 0.1, decibels: isLoud ? -25 : -58))
        }
        return watch
    }

    private static func faces(_ check: SafetyTests.Check) {
        let now = Date()
        func face(_ options: PillOptions, after seconds: Double, _ change: (inout PillInputs) -> Void = { _ in }) -> PillFace {
            var input = PillInputs(phase: .recording, levels: [0.2, 0.4], recordingStarted: now)
            input.signals.pressedAt = now
            change(&input)
            return PillFace.make(input, options: options, now: now.addingTimeInterval(seconds))
        }
        let old = PillOptions.threePointZero
        let new = PillOptions.all

        var plain = face(old, after: 0)
        check("with everything off the pill is there at the press, as in 3.0",
            plain.state == .recording && plain.started == now && plain.hearing == .fine && plain.actions.isEmpty && plain.note == nil, "\(plain.state)")
        plain = face(old, after: 20)
        check("with everything off silence says nothing", plain.hearing == .fine && plain.state == .recording, "")
        plain = PillFace.make(cleaningUp(since: now), options: old, now: now.addingTimeInterval(9))
        check("with everything off cleanup is called Polishing and offers nothing",
            plain.spoken == "Polishing" && plain.note == nil && plain.actions.isEmpty, plain.spoken)

        check("a press shows no pill for the first 150 ms", face(new, after: 0.1).isHidden, "")
        check("after that it does", !face(new, after: 0.16).isHidden, "")
        check("a tap that waits for a second one shows no pill", face(new, after: 0.35) { $0.isWaitingForSecondTap = true }.isHidden, "")
        check("a pill that was shown does not go away again while the tap waits",
            !face(new, after: 0.35) { $0.isWaitingForSecondTap = true; $0.wasShown = true }.isHidden, "")
        check("hands-free shows at once", !face(new, after: 0) { $0.handsFree = true }.isHidden, "")
        var none = new
        none.delay = 0
        check("with no delay chosen it is there at the press", !face(none, after: 0).isHidden, "")
        var slow = new
        slow.delay = 0.3
        check("with 300 ms chosen it waits that long", face(slow, after: 0.29).isHidden && !face(slow, after: 0.31).isHidden, "")

        let waiting = face(new, after: 0.5)
        check("until the microphone delivers, the pill is arming and has no clock", waiting.state == .arming && waiting.started == nil, "\(waiting.state)")
        let armed = now.addingTimeInterval(0.2)
        let live = face(new, after: 0.5) { $0.signals.sound = sound(from: now, first: 0.2, until: 0.5) }
        check("the clock starts with the first samples, not with the press", live.state == .recording && live.started == armed, "")

        func quiet(_ seconds: Double, loud: Bool = false) -> PillFace {
            face(new, after: seconds) {
                $0.signals.sound = sound(from: now, until: seconds, voice: loud ? 1 : nil)
                $0.signals.microphone = "Desk Microphone"
            }
        }
        check("2.9 s without sound is still fine", quiet(2.9).hearing == .fine, "")
        check("3 s without sound says Not hearing you, with the microphone's name",
            quiet(3.1).hearing == .quiet && quiet(3.1).spoken.contains("Not hearing you on Desk Microphone"), quiet(3.1).spoken)
        check("8 s without sound says it more clearly", quiet(8.1).hearing == .silent, "")
        check("once there was sound it never says so", quiet(30, loud: true).hearing == .fine, "")
        let dead = face(new, after: 3.1) { $0.signals.sound = SoundWatch(openedAt: now) }
        check("a microphone that delivers nothing at all is said after 3 s", dead.state == .recording && dead.hearing == .silent, "\(dead.state)")

        func cleaning(_ seconds: Double, _ options: PillOptions = new) -> PillFace {
            PillFace.make(cleaningUp(since: now), options: options, now: now.addingTimeInterval(seconds))
        }
        check("cleanup under 3 s offers nothing", cleaning(2.9).note == nil && cleaning(2.9).state == .cleaning, "")
        check("cleanup over 3 s offers Esc: paste as heard", cleaning(3.1).note == PillWords.escAsHeard, "")
        check("its buttons are Paste as heard and Cancel", cleaning(1).actions == [.pasteAsHeard, .cancel], "")

        var busy = PillInputs(phase: .recording, recordingStarted: now, handsFree: true)
        busy.signals.finishing = 1
        busy.signals.sound = sound(from: now, until: 0)
        let both = PillFace.make(busy, options: new, now: now)
        check("a new recording shows while the last one is finishing", both.state == .recording && both.finishing == 1 && both.spoken.contains("still finishing"), both.spoken)

        var asking = busy
        asking.signals.asking = .cancel(47)
        let question = PillFace.make(asking, options: new, now: now)
        check("a question shows with its two answers", question.state == .asking("Cancel 0:47?") && question.actions == [.yes, .no], "\(question.state)")

        var input = PillInputs(phase: .recording, recordingStarted: now)
        input.signals.pressedAt = now
        check("the pill knows when it will change next: when it appears",
            PillFace.nextChange(input, options: new, now: now) == now.addingTimeInterval(0.15), "")
        input.signals.sound = sound(from: now, until: 2.9)
        check("then when the silence is said",
            PillFace.nextChange(input, options: new, now: now.addingTimeInterval(2.9)) == now.addingTimeInterval(3), "")
        input.signals.sound = sound(from: now, until: 2.9, voice: 1)
        let gap = PillFace.nextChange(input, options: new, now: now.addingTimeInterval(2.9))?.timeIntervalSince(now) ?? 0
        check("and once there was a voice only when samples stop coming", gap > 5.7 && gap < 6, "\(gap)")
        check("nothing is waited for when the pill is hidden", PillFace.nextChange(PillInputs(), options: new, now: now) == nil, "")
        check("an ended dictation waits for nothing", PillFace.nextChange(PillInputs(phase: .done("Pasted")), options: new, now: now) == nil, "")
    }

    private static func words(_ check: SafetyTests.Check) {
        func ending(_ pasted: Bool, _ cleanup: DictationRun.Cleanup?, wanted: Bool = true, paste: Bool = true, other: String? = nil) -> String {
            PillWords.ending(pasted: pasted, wantedPaste: paste, cleanup: other ?? cleanup?.rawValue, cleanupWanted: wanted)
        }
        check("cleaned and pasted is Pasted", ending(true, .used) == "Pasted" && ending(true, .unchanged) == "Pasted", "")
        check("two words that need no cleanup are Pasted", ending(true, .tooShort) == "Pasted", "")
        check("a model that was not loaded is Pasted as heard", ending(true, .notReady) == "Pasted as heard", "")
        check("a cleanup that was refused is Pasted as heard", ending(true, nil, other: CleanupRefusal.swearing.rawValue) == "Pasted as heard", "")
        check("cleanup switched off by the owner is just Pasted", ending(true, .off, wanted: false) == "Pasted", "")
        check("no paste says where to press Command-V", ending(false, .used) == "Copied. Press ⌘V", "")
        check("copy only, as chosen, is Copied", ending(false, .used, paste: false) == "Copied", "")
        check("VoiceOver hears keys as words", PillWords.spokenKeys("Copied. Press ⌘V") == "Copied. Press Command V", "")
        let face = PillFace(state: .recording, handsFree: true, chip: PillWords.selected(12))
        check("VoiceOver reads a hands-free recording and what is selected",
            face.spoken == "Recording hands-free. Tap the shortcut to finish.. 12 words selected", face.spoken)
        check("one word selected is singular", PillWords.selected(1) == "1 word selected", "")
        let font = NSFont.systemFont(ofSize: LiveWordsView.fontSize)
        let long = "Please send the notes to the whole team and close the tickets before Friday because the last ferry leaves the harbor at seven and nobody wants to wait"
            .split(separator: " ").map { LiveWord(text: String($0), isSure: true) }
        let tail = LiveWords.tail(long, fitting: 256, font: font)
        check("the words while talking begin with a whole word: the newest that fit two lines, and not one fewer",
            tail.count > 4 && tail.count < long.count && tail == Array(long.suffix(tail.count))
                && LiveWords.tail(Array(long.suffix(tail.count + 1)), fitting: 256, font: font).count == tail.count, "\(tail.count) of \(long.count)")
        check("a few words are all shown",
            LiveWords.tail(Array(long.prefix(5)), fitting: 256, font: font).count == 5 && LiveWords.tail([], fitting: 256, font: font).isEmpty, "")
        let cleaning = PillFace(state: .cleaning, note: PillWords.escAsHeard, actions: [.pasteAsHeard, .cancel])
        check("beside the button Paste as heard, the hint that says the same is left out",
            cleaning.drawn(with: cleaning.actions).note == nil && cleaning.drawn(with: []).note == PillWords.escAsHeard
                && PillFace(state: .recording, note: PillWords.stillLoading, actions: [.stop]).drawn(with: [.stop]).note == PillWords.stillLoading, "")
        check("levels and the clock announce nothing",
            PillFace(state: .recording, levels: [0.1]).announcementKey == PillFace(state: .recording, levels: [0.9], started: Date()).announcementKey, "")
        check("every pill feature has its own id in the pill group",
            Set(Feature.pillFeatures.map(\.id)).count == Feature.pillFeatures.count
                && Feature.pillFeatures.allSatisfy { $0.id.hasPrefix("pill.") && $0.group == .pill && !$0.line.contains("\u{2014}") }, "")
    }

    private static func looks(_ check: SafetyTests.Check) {
        for page in [0.0, 1.0] {
            let name = page == 0 ? "a black page" : "a white page"
            let text = [PillInk.textInk, PillInk.quietInk, PillInk.warningInk].map { PillInk.contrast($0, page: page) }
            check("text on the pill has a contrast of at least 4.5 on \(name)", text.allSatisfy { $0 >= 4.5 }, text.map { String(format: "%.1f", $0) }.joined(separator: " "))
            let marks = [PillInk.recordingInk, PillInk.successInk, PillInk.violetInk, PillInk.dimInk].map { PillInk.contrast($0, page: page) }
            check("its marks have at least 3 on \(name)", marks.allSatisfy { $0 >= 3 }, marks.map { String(format: "%.1f", $0) }.joined(separator: " "))
        }
        let names = PillShots.faces().map(\.name)
        check("every state has a stand-in to render", names.count >= 25 && Set(names).count == names.count, "\(names.count)")
        check("every button has words for VoiceOver", PillAction.allCases.allSatisfy { !$0.title.isEmpty && !$0.help.isEmpty }, "")
    }

    private static func placing(_ check: SafetyTests.Check) {
        let screen = NSRect(x: 0, y: 40, width: 1_440, height: 820)
        let bottom = PillPlacing.anchor(in: screen, place: .bottom, dragged: nil, caret: nil, field: nil)
        check("at the bottom the pill stands where 3.0 had it", bottom == .init(x: 720, y: 124), "\(bottom)")
        let top = PillPlacing.anchor(in: screen, place: .top, dragged: nil, caret: nil, field: nil)
        check("at the top it hangs under the menu bar", top == .init(x: 720, y: 850, hangs: true), "\(top)")

        let small = PillPlacing.frame(for: CGSize(width: 200, height: 68), at: bottom, margin: 14)
        let tall = PillPlacing.frame(for: CGSize(width: 368, height: 130), at: bottom, margin: 14)
        check("a pill that grows keeps its foot and its middle", small.minY == tall.minY && small.midX == tall.midX && small.minY == 110, "\(small) \(tall)")
        let hung = PillPlacing.frame(for: CGSize(width: 200, height: 68), at: top, margin: 14)
        let hungTall = PillPlacing.frame(for: CGSize(width: 368, height: 130), at: top, margin: 14)
        check("one that hangs keeps its head", hung.maxY == hungTall.maxY && hung.maxY == 864, "\(hung)")

        let line = NSRect(x: 300, y: 60, width: 800, height: 36)
        let caret = NSRect(x: 420, y: 68, width: 1, height: 18)
        let near = PillPlacing.anchor(in: screen, place: .cursor, dragged: nil, caret: caret, field: line)
        check("near the cursor it stands above the line being written, never on it", near.y >= line.maxY && !near.hangs && abs(near.x - 420) <= 1, "\(near)")
        let high = NSRect(x: 300, y: 800, width: 800, height: 36)
        let under = PillPlacing.anchor(
            in: screen, place: .cursor, dragged: nil, caret: NSRect(x: 420, y: 808, width: 1, height: 18), field: high)
        check("with no room above it hangs below the line", under.hangs && under.y <= high.minY, "\(under)")
        let page = NSRect(x: 100, y: 60, width: 1_200, height: 760)
        let low = PillPlacing.anchor(in: screen, place: .cursor, dragged: nil, caret: NSRect(x: 400, y: 120, width: 1, height: 18), field: page)
        let up = PillPlacing.anchor(in: screen, place: .cursor, dragged: nil, caret: NSRect(x: 400, y: 700, width: 1, height: 18), field: page)
        check("on a page it goes to the end the writing is not at", low == top && up == bottom, "\(low) \(up)")
        check("with no cursor known it is at the bottom", PillPlacing.anchor(in: screen, place: .cursor, dragged: nil, caret: nil, field: nil) == bottom, "")

        // A place from before the edge was kept.
        let old = PillPlacing.anchor(in: screen, place: .bottom, dragged: [0.5, 0.25], caret: nil, field: nil)
        check("a place saved as a middle still works", old == .init(x: 720, y: 225), "\(old)")
        check("a caret is turned from top-left to bottom-left counting",
            CaretFinder.flipped(CGRect(x: 10, y: 100, width: 2, height: 20), height: 900) == NSRect(x: 10, y: 780, width: 2, height: 20), "")
    }

    // MARK: Microphones

    private static func microphones(_ check: SafetyTests.Check) {
        let desk = AudioDevices.Input(uid: "desk", name: "Desk Microphone"), mac = AudioDevices.Input(uid: "mac", name: "MacBook Pro Microphone")
        let order = [Microphones.Ranked(uid: "pods", name: "AirPods"), Microphones.Ranked(uid: "desk", name: "Desk Microphone")]
        check("the first connected microphone of the order wins", Microphones.first(of: order, in: [mac, desk]) == "desk", "")
        check("none of them connected leaves it to macOS", Microphones.first(of: order, in: [mac]) == nil, "")
        check("a new microphone goes to the end of the list, one that is away stays in it",
            Microphones.listed(order, connected: [mac, desk]).map(\.uid) == ["pods", "desk", "mac"], "")
        check("a headset at 16 kHz is in call quality, one at 48 kHz or a wired one is not",
            Microphones.isCallQuality(bluetooth: true, sampleRate: 16_000) && !Microphones.isCallQuality(bluetooth: true, sampleRate: 48_000)
                && !Microphones.isCallQuality(bluetooth: false, sampleRate: 16_000), "")

        let all = MicCheck.sentences.joined(separator: " ")
        check("both sentences heard right is 100 %", MicCheck.accuracy(of: all.lowercased()) == 1, "")
        let half = MicCheck.accuracy(of: "the ferry leaves the harbor at seven every morning")
        check("one of two sentences is about half", half > 0.4 && half < 0.6, "\(half)")
        check("nothing heard is nothing", MicCheck.accuracy(of: "") == 0, "")
        func sound(room: Float) -> [Float] {
            (0..<32_000).map { (index: Int) -> Float in
                let tone = Float(sin(Double(index) * 0.2))
                return index % 16_000 < 8_000 ? tone * 0.3 : tone * room
            }
        }
        let voice = sound(room: 0.003), noisy = sound(room: 0.1)
        check("a voice far above the room is clearer than one in noise", MicCheck.clarity(of: voice) > MicCheck.clarity(of: noisy) + 20, "")
        let good = MicCheck.judge(uid: "a", name: "A", samples: noisy, heard: all), bad = MicCheck.judge(uid: "b", name: "B", samples: voice, heard: "the ferry")
        check("words count for more than a clear sound", good.score > bad.score, "")
    }

    /// A recorder without a microphone: `open` and `close` are counted.
    final class Recorder: AudioRecorder {
        var opened: [String] = []
        var closed = 0
        var fails = false
        /// Those that are plugged in. The recorder is given the first that has not failed.
        var connected: [String] = []
        private var isUp = false
        override func actual(_ microphone: String) -> String { microphone }
        func findsNext() {
            nextMicrophone = { [weak self] failed in
                failed.formIntersection(self?.connected ?? [])
                return self?.connected.first { !failed.contains($0) }
            }
        }
        override var isOpen: Bool { isUp }
        override func open(_ microphone: String) throws {
            if fails { throw SottoError.noInputDevice }
            opened.append(microphone)
            isUp = true
        }
        override func close() {
            if isUp { closed += 1 }
            isUp = false
        }
    }

    private static func recorder(_ check: SafetyTests.Check) async {
        let recorder = Recorder()
        var changes: [MicrophoneChange] = []
        recorder.followsChanges = true
        recorder.nextMicrophone = { _ in "next" }
        recorder.onChange = { changes.append($0) }
        try? recorder.start(writer: nil, microphone: "first")
        recorder.take([Float](repeating: 0.2, count: 16_000))
        recorder.microphoneChanged()
        check("a microphone that changes is let go and the next one opened", recorder.opened == ["first", "next"] && recorder.closed == 1, "\(recorder.opened)")
        recorder.take([Float](repeating: 0.1, count: 8_000))
        check("the change is said at once, and that it goes on not before the next one delivers", changes == [.lost], "\(changes)")
        await wait { changes.count == 2 }
        check("then it is", changes == [.lost, .switched(to: nil)], "\(changes)")
        check("what was said so far can be read while recording",
            recorder.soFar().count == 24_000 && recorder.soFar(from: 16_000).part.count == 8_000, "\(recorder.soFar().count)")
        let samples = recorder.stop()
        check("what was said before and after the change is all there", samples.count == 24_000 && samples.first == 0.2 && samples.last == 0.1, "\(samples.count)")

        let gone = Recorder()
        gone.followsChanges = true
        try? gone.start(writer: nil, microphone: "first")
        gone.take([Float](repeating: 0.2, count: 16_000))
        gone.fails = true
        gone.microphoneChanged()
        check("with no microphone left the recording still holds what was said", !gone.isOpen && gone.isRunning && gone.stop().count == 16_000, "")

        let old = Recorder()
        try? old.start(writer: nil, microphone: "first")
        old.microphoneChanged()
        check("with the feature off nothing is reopened, as in 3.0", old.opened == ["first"] && old.closed == 0, "")
        _ = old.stop()
    }

    private static func block(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    /// Lets what the recorder put on the main queue arrive.
    private static func arrive() async { await pause(0.03) }

    /// T2 and T6: microphones that open and deliver nothing, deliver late, or fall silent.
    private static func deadMicrophones(_ check: SafetyTests.Check) async {
        let voice = [Float](repeating: 0.2, count: 1_360)
        func recorder(_ connected: [String]) -> (Recorder, () -> [MicrophoneChange]) {
            let recorder = Recorder()
            var changes: [MicrophoneChange] = []
            recorder.connected = connected
            recorder.findsNext()
            recorder.followsChanges = true
            recorder.onChange = { changes.append($0) }
            try? recorder.start(writer: nil, microphone: connected[0])
            return (recorder, { changes })
        }
        func later(_ seconds: Double) -> Date { Date().addingTimeInterval(seconds) }

        var (mic, changes) = recorder(["pods", "mac"])
        mic.look(later(4))
        check("T6: a slow microphone is left alone while it wakes up", mic.opened == ["pods"] && changes().isEmpty, "\(mic.opened)")
        mic.take(voice)
        await arrive()
        check("T6: and nothing is said when it delivers", changes().isEmpty, "\(changes())")
        _ = mic.stop()

        (mic, changes) = recorder(["pods", "mac"])
        mic.microphoneChanged()
        check("a headset that changes to its call mode before it delivers has lost nothing", mic.opened == ["pods", "pods"] && changes().isEmpty, "\(changes())")
        _ = mic.stop()

        (mic, changes) = recorder(["pods", "mac"])
        mic.take(voice)
        await arrive()
        mic.look(later(2))
        check("T2: one that falls silent is replaced by another one, never by itself", mic.opened == ["pods", "mac"], "\(mic.opened)")
        await arrive()
        check("T2: the new one is not named before it delivers", changes() == [.lost], "\(changes())")
        mic.look(later(20))
        await arrive()
        check("T2: when that one delivers nothing either, it is said that none is left", changes() == [.lost, .gone], "\(changes())")
        for step in 0..<200 { mic.look(later(20 + Double(step))) }
        await arrive()
        check("T2: that stays so, and the last one is opened again only now and then",
            changes() == [.lost, .gone] && mic.opened.count > 2 && mic.opened.count < 12, "\(changes()) \(mic.opened.count)")
        mic.take(voice)
        await arrive()
        check("T2: until it does deliver", changes().last == .switched(to: nil), "\(changes())")
        check("T2: and all that arrived is kept", mic.stop().count == 2 * voice.count, "")

        (mic, changes) = recorder(["pods"])
        mic.take(voice)
        await arrive()
        mic.look(later(2))
        await arrive()
        check("T2: with only one microphone it is said at once", changes() == [.gone], "\(changes())")
        mic.connected = ["pods", "desk"]
        mic.look(later(2.5))
        check("T2: one that is plugged in then is taken", mic.opened.last == "desk", "\(mic.opened)")
        _ = mic.stop()

        // The main thread is blocked here for longer than a dead microphone is given, while sound goes on arriving.
        (mic, changes) = recorder(["pods", "mac"])
        nonisolated(unsafe) let busy = mic
        let tap = Task.detached {
            for _ in 0..<25 {
                busy.take(voice)
                usleep(85_000)
            }
        }
        await pause(0.1)
        block(AudioRecorder.silenceLimit + 0.4)
        mic.look()
        check("T6: a busy main thread never costs a healthy microphone", mic.opened == ["pods"], "\(mic.opened)")
        _ = await tap.value
        await arrive()
        check("T6: and nothing is said about it", changes().isEmpty, "\(changes())")
        _ = mic.stop()

        weak var kept: NSObject?
        autoreleasepool {
            let engine = NSObject()
            kept = engine
            HeldAWhile.hold(engine, seconds: 0.3)
        }
        await pause(0.05)
        check("T1: an engine that is let go lives on until its notice is over", kept != nil, "")
        await wait(3) { kept == nil }
        check("T1: and not for longer", kept == nil, "")
    }

    /// T2, T3 and T4: what counts as samples, and what as a voice.
    private static func soundWatch(_ check: SafetyTests.Check) async {
        let now = Date()
        func at(_ seconds: Double) -> Date { now.addingTimeInterval(seconds) }
        var watch = sound(from: now, until: 5, voice: 1)
        check("T2: a microphone that stops after the first word is said after 3 s", watch.hearing(at(5.5)) == .fine && watch.hearing(at(8.1)) == .silent, "")
        check("T2: and still is after minutes", watch.hearing(at(300)) == .silent && watch.isMissing(at(300)), "")
        watch.lost()
        watch.switched(at: at(9))
        watch.take(MicSound(at: at(9.1), seconds: 0.1, decibels: -58))
        for step in 1..<90 { watch.take(MicSound(at: at(9.1 + Double(step) * 0.1), seconds: 0.1, decibels: -100, isEmpty: true)) }
        check("T2: after a change the new microphone has to be heard too", watch.hearing(at(12.2)) == .quiet && watch.hearing(at(18)) == .silent, "")
        check("the clock goes on from the first samples", watch.startedAt == now, "")
        var muted = sound(from: now, until: 3, voice: 1)
        for step in 0..<90 { muted.take(MicSound(at: at(3 + Double(step) * 0.1), seconds: 0.1, decibels: -100, isEmpty: true)) }
        check("T2: eight seconds of nothing but zeros are no sound", muted.hearing(at(9)) == .fine && muted.hearing(at(11.9)) == .silent, "")

        var quiet = SoundWatch(openedAt: now)
        for step in 0..<100 {
            quiet.take(MicSound(at: at(Double(step) * 0.1), seconds: 0.1, decibels: step % 10 < 4 ? -46 : -60))
        }
        check("T4: quiet speech is a voice", quiet.hearing(at(10)) == .fine && quiet.lastVoiceAt.map { at(10).timeIntervalSince($0) < 1 } == true, "")
        var click = sound(from: now, until: 3)
        click.take(MicSound(at: at(3.1), seconds: 0.085, decibels: -20))
        check("one loud buffer is no voice", click.voiceAt == nil, "")
        var fan = SoundWatch(openedAt: now)
        for step in 0..<600 { fan.take(MicSound(at: at(Double(step) * 0.1), seconds: 0.1, decibels: -46 + Float(step % 7) * 0.6)) }
        check("the even noise of a room is none either", fan.lastVoiceAt == nil, "")
        var words = sound(from: now, until: 9)
        words.heardWords(areSure: false, at: at(5))
        check("T4: it never says that it hears nothing while words appear", words.hearing(at(9)) == .fine, "")
        check("T4: words that may still change keep nobody awake", words.lastVoiceAt == nil, "")
        words.heardWords(areSure: true, at: at(8))
        check("T4: sure ones do", words.lastVoiceAt == at(8), "")

        // The public clips, where they are: lowered to about -46 and -56 dB, and written down well by the speech model.
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/sotto-eval/dictation/audio")
        let clips = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.contains("-quiet-") && $0.hasSuffix(".wav") }
        guard !clips.isEmpty else { return print("NOTE  the quiet clips are not on this Mac") }
        var missed: [String] = []
        for clip in clips {
            guard let samples = try? SelfTest.loadAudio(folder.appendingPathComponent(clip)) else { continue }
            var watch = SoundWatch(openedAt: now)
            var longest = 0.0
            for start in stride(from: 0, to: samples.count - 1_360, by: 1_360) {
                let time = at(Double(start) / 16_000)
                watch.take(MicSound(Array(samples[start..<start + 1_360]), at: time))
                longest = max(longest, time.timeIntervalSince(watch.lastVoiceAt ?? now))
            }
            if longest >= SoundWatch.quietAfter { missed.append(clip) }
        }
        check("T4: none of the \(clips.count) quiet public clips is ever silence", missed.isEmpty, "\(missed)")
    }

    /// T3 and T4 in a hands-free recording, T7 at its end.
    private static func trueLines(_ model: AppModel, _ check: SafetyTests.Check) async {
        let mic = LiveMic()
        guard let desk = try? Desk(model, mic: mic) else { return check("a pill desk", false, "") }
        allOn(model.settings, except: [.pillLiveWords])
        model.settings.cleanupEnabled = false
        model.settings.playSounds = true
        desk.hears("a long thought")
        (DictationController.handsFreeAsks, DictationController.handsFreeStops) = (0.4, 2.5)
        func own() { for _ in 0..<4 { mic.onLevel?(MicSound(seconds: 0.085, decibels: -24)) } }
        desk.controller.toggle()
        mic.emit(0.05)
        await wait(4) { desk.controller.pill.asking == .stillThere }
        own()
        check("T3: the question is not answered by its own sound", desk.controller.pill.asking == .stillThere && desk.controller.pill.sound.lastVoiceAt == nil, "")
        await wait(6) { !desk.controller.isRecording }
        check("T3: so a forgotten recording stops", !desk.controller.isRecording, "")
        await desk.settle()
        await wait(5) { desk.controller.phase == .idle }
        model.settings.playSounds = false

        // Nothing arrives at all: hands-free ends all the same.
        desk.controller.toggle()
        await wait(6) { !desk.controller.isRecording }
        check("hands-free also ends when nothing arrives any more", !desk.controller.isRecording, "")
        await desk.settle()
        await wait(5) { desk.controller.phase == .idle }
        (DictationController.handsFreeAsks, DictationController.handsFreeStops) = (60, 180)

        // Longer than a slow headset needs to open.
        mic.exact = 0
        desk.controller.hotkeyDown()
        await pause(1.6)
        desk.controller.hotkeyUp()
        await wait { desk.controller.phase != .recording }
        check("T7: a held key with nothing from the microphone blames the microphone",
            desk.face.state == .problem("No sound came from Desk Microphone. Nothing was recorded"), "\(desk.face.state)")
        await wait(6) { desk.controller.phase == .idle }
        mic.exact = nil

        desk.controller.toggle()
        mic.emit(0.6)
        mic.onChange?(.lost)
        mic.onChange?(.gone)
        check("T2: with no microphone left the pill says that nothing is recorded, not Now on",
            desk.face.hearing == .silent && desk.face.spoken == PillWords.noneLeft && desk.face.note == nil, desk.face.spoken)
        await pause(0.4)
        desk.controller.toggle()
        var seen: [DictationController.Phase] = []
        let watch = desk.controller.$phase.sink { seen.append($0) }
        await desk.settle()
        await wait(6) { desk.controller.phase == .notice(PillWords.cutOff) }
        check("T2: at the end it says that the end may be missing", seen.contains(.done("Pasted")) && seen.last == .notice(PillWords.cutOff), "\(seen)")
        watch.cancel()
        await wait(6) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    /// T9: the offer to paste as heard is only made where it can be kept.
    private static func offers(_ model: AppModel, _ check: SafetyTests.Check) async {
        let now = Date()
        let none = PillFace.make(cleaningUp(since: nil), options: .all, now: now.addingTimeInterval(9))
        check("T9: work that cannot be pasted as heard offers neither the key nor the button", none.note == nil && none.actions == [.cancel], "\(none.actions)")
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = true
        desk.models.polish = .ready
        desk.hears("um the ferry leaves at seven")
        var isCleaning = false
        desk.controller.chain.steps[.cleanup] = { draft, tools in
            tools.onPolishing()
            isCleaning = true
            try? await Task.sleep(nanoseconds: 600_000_000)
            return draft
        }
        PillFace.offerAfter = 0.1
        defer { PillFace.offerAfter = 3 }
        await desk.dictate()
        await wait { isCleaning }
        await pause(0.2)
        check("a dictation offers both", desk.face.note == PillWords.escAsHeard && desk.face.actions.contains(.pasteAsHeard), "\(desk.face.actions)")
        await desk.settle()
        await wait(5) { desk.controller.phase == .idle }
        isCleaning = false
        guard let id = desk.store.items.first?.id else { return check("T9: a dictation", false, "") }
        desk.controller.repolish(id)
        await wait { isCleaning }
        await pause(0.2)
        check("T9: Clean Up Again from History offers neither",
            desk.face.state == .cleaning && desk.face.note == nil && desk.face.actions == [.cancel], "\(desk.face.note ?? "none") \(desk.face.actions)")
        await desk.settle()
        await wait(5) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    /// T11: the keys of a held note begin like the usual trigger, and both hear of N in no fixed order.
    private static func heldNote(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        let wasOn = model.settings.modifierChordEnabled
        model.settings.modifierChordEnabled = true
        defer { model.settings.modifierChordEnabled = wasOn }
        let keys = ModifierHotkey(controller: desk.controller, settings: model.settings, permissions: model.permissions, listens: false)
        let chord = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags([.control, .option]).rawValue | 0x0001 | 0x0020)
        for shortcutFirst in [true, false] {
            keys.handle(type: .flagsChanged, flags: chord)
            let first = desk.controller.recordingID
            if shortcutFirst { desk.controller.startHeld(for: .note) }
            keys.handle(type: .keyDown, flags: chord, key: 45)
            if !shortcutFirst { desk.controller.startHeld(for: .note) }
            check("T11: the recording of a held note goes on, \(shortcutFirst ? "shortcut" : "key monitor") first",
                first != nil && desk.controller.isRecording && desk.controller.recordingID != first, "")
            keys.handle(type: .flagsChanged, flags: [])
            check("and lifting Control and Option does not end it", desk.controller.isRecording, "")
            desk.controller.discard()
        }
        keys.handle(type: .flagsChanged, flags: chord)
        keys.handle(type: .keyDown, flags: chord, key: 45)
        check("another app's shortcut still drops what the chord began", !desk.controller.isRecording, "")
        keys.handle(type: .flagsChanged, flags: [])
        await wait(4) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    /// T8 and T13: what takes a click, and that the pill stays where it is.
    private static func inPlace(_ model: AppModel, _ check: SafetyTests.Check) async {
        let screen = NSRect(x: 0, y: 40, width: 1_440, height: 820)
        let words = "so the ferry leaves at seven and we should book the tickets before Friday because the last one was full and nobody told us"
        func live(_ count: Int) -> [LiveWord] { words.split(separator: " ").prefix(count).map { LiveWord(text: String($0), isSure: true) } }
        func size(_ words: [LiveWord], look: PillLook = .classic) -> CGSize {
            NSHostingView(rootView: PillView(face: PillFace(state: .recording, live: words), look: look)).fittingSize
        }
        for look in PillLook.allCases {
            let (none, one, two) = (size([], look: look), size(live(2), look: look), size(live(24), look: look))
            check("T13: a second line of words needs no more room, \(look.rawValue)", one == two && one.height > none.height, "\(one) \(two)")
            // Dropped with words showing, in either half: the same place without them and with them.
            let alone = CGSize(width: none.width - 28, height: none.height - 28)
            for middle in [300.0, 700.0] {
                let dropped = NSRect(x: 600 - alone.width / 2, y: middle, width: alone.width, height: alone.height)
                let anchor = PillPlacing.anchor(in: screen, place: .bottom, dragged: PillPlacing.spot(of: dropped, in: screen), caret: nil, field: nil)
                let after = [none, one, two].map { size in
                    PillPlacing.pill(of: alone, in: PillPlacing.frame(for: size, at: anchor, margin: PillView.margin), hangs: anchor.hangs, margin: PillView.margin)
                }
                check("T13: a pill dropped at \(Int(middle)) stays there, \(look.rawValue)",
                    after.allSatisfy { abs($0.minY - dropped.minY) <= 1 && abs($0.midX - dropped.midX) <= 1 }, "\(after.map(\.minY))")
            }
        }

        guard let desk = try? Desk(model, mic: LiveMic()) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        desk.hears("nothing")
        let live2 = desk.controller.liveWords
        (live2.every, live2.firstAfter) = (0.1, 0.1)
        live2.isHot = { false }
        live2.hear = { _ in words.split(separator: " ").enumerated().map { (String($1), Double($0) * 0.02, Float(1)) } }
        let hud = HUDController(controller: desk.controller, settings: model.settings, offscreen: true)
        let window = hud.window
        var point = NSPoint(x: 0, y: 0)
        hud.mouseLocation = { point }
        check("T8: at rest the panel takes no clicks", window.ignoresMouseEvents, "")
        desk.controller.toggle()
        desk.mic.emit(0.6)
        await wait(5) { window.isVisible && window.frame.height > 90 }
        await pause(0.2)
        let pill = hud.pillFrame
        check("T8: with words showing the pill is only a part of its panel", window.frame.contains(pill) && pill.height < window.frame.height / 2, "\(pill) \(window.frame)")
        for (name, spot) in [
            ("the words", NSPoint(x: pill.midX, y: window.frame.maxY - 24)), ("the clear margin", NSPoint(x: pill.midX, y: window.frame.minY + 4)),
            ("the room beside the pill", NSPoint(x: window.frame.minX + 6, y: pill.midY)),
            ("the corner of its box", NSPoint(x: pill.minX + 1, y: pill.minY + 1)),
        ] {
            point = spot
            await pause(0.15)
            check("T8: a click on \(name) goes to the app underneath", window.ignoresMouseEvents && !hud.model.isPointedAt, "")
        }
        point = NSPoint(x: pill.midX, y: pill.midY)
        await wait(3) { !window.ignoresMouseEvents }
        check("T8: the pill itself takes it", !window.ignoresMouseEvents && hud.model.isPointedAt, "")
        await pause(0.2)
        check("T13: pointing at it leaves its foot where it was", hud.pillFrame.minY == pill.minY && abs(hud.pillFrame.midX - pill.midX) <= 1, "\(hud.pillFrame) \(pill)")
        point = .zero
        desk.controller.toggle()
        await desk.settle()
        await wait(10) { !window.isVisible }
        check("T8: and gone it takes none", window.ignoresMouseEvents, "")
        try? FileManager.default.removeItem(at: desk.file)
    }

    /// T10 and T41: the list on screen is what is used, and the check's button does what it says.
    private static func order(_ model: AppModel, _ check: SafetyTests.Check) {
        let settings = model.settings
        let saved = settings.microphoneUID
        defer {
            settings.microphoneUID = saved
            settings.reset(.micOrder)
            settings.setOn(.pillMicOrder, false)
        }
        let connected = Microphones.Connected(
            inputs: [.init(uid: "line", name: "Line"), .init(uid: "pods", name: "AirPods"), .init(uid: "usb", name: "USB Microphone"), .init(uid: "mac", name: "Mac")],
            standard: "pods", builtIn: "mac")
        func wanted() -> String { Microphones.wanted(settings, connected: connected) }
        func next(_ dead: Set<String>) -> String? {
            var dead = dead
            return Microphones.next(settings, leavingOut: &dead, connected: connected)
        }
        settings.reset(.micOrder)
        settings.microphoneUID = "usb"
        settings.setOn(.pillMicOrder, true)
        check("T41: with nothing moved yet the first of the list is used, and it is the chosen one",
            wanted() == "usb" && Microphones.listed(settings, connected).first?.uid == "usb", wanted())
        settings.microphoneUID = ""
        check("T41: with none chosen it is the system default", wanted() == "pods" && Microphones.listed(settings, connected).first?.uid == "pods", wanted())
        Microphones.use(uid: "mac", name: "Mac", settings, connected)
        check("T10: with the order on the button puts it first", wanted() == "mac" && settings.microphoneUID.isEmpty, wanted())
        settings.setOn(.pillMicOrder, false)
        settings.reset(.micOrder)
        Microphones.use(uid: "usb", name: "USB Microphone", settings, connected)
        check("T10: with it off the button chooses the microphone", wanted() == "usb" && settings[.micOrder].isEmpty, wanted())
        check("T2: after the chosen one comes the system default, then the one in the Mac, then nothing",
            next(["usb"]) == "" && next(["usb", "pods"]) == "mac" && next(["usb", "pods", "mac"]) == nil, "")
        let checking = MicCheck()
        checking.run([], transcriber: model.transcriber, isRecording: true)
        check("T10: the check waits while something is recorded", checking.phase == .problem("Finish the recording that is running first.") && !MicCheck.isRunning, "")
        let silent = MicCheck(results: [.init(uid: "a", name: "A", accuracy: 0, clarity: 20)])
        check("T10: a check in which nothing was heard recommends nothing", silent.best == nil, "")
        let escape = [Feature.pillEscapeStops, .pillSkipCleanup].map(\.line).joined()
        check("T60: both lines about Escape say when it does what", escape.contains("until the pill offers") && escape.contains("longer than 3 seconds"), escape)
    }

    // MARK: A dictation

    /// A microphone that changes in the middle, as the controller and the pill see it (R7),
    /// and the pill between the release and the first step (R20).
    private static func changing(_ model: AppModel, _ check: SafetyTests.Check) async {
        let mic = LiveMic()
        guard let desk = try? Desk(model, mic: mic) else { return check("a pill desk", false, "") }
        allOn(model.settings, except: [.pillLiveWords])
        model.settings.cleanupEnabled = false
        desk.hears("before and after the change")
        desk.controller.toggle()
        mic.emit(0.6)
        check("the recorder is told to go on when the microphone changes", mic.followsChanges, "")
        mic.onChange?(.lost)
        let lost = desk.face
        check("a microphone lost in the middle is said in the pill at once",
            lost.hearing == .silent && lost.spoken.contains("Reconnecting"), lost.spoken)
        mic.onChange?(.switched(to: "MacBook Pro Microphone"))
        mic.emit(0.05)
        let back = desk.face
        check("when the next one took over the pill names it and goes on",
            back.hearing == .fine && back.note == "Now on MacBook Pro Microphone" && desk.controller.isRecording, back.note ?? "none")

        var seen: [DictationController.Phase] = []
        let watch = desk.controller.$phase.sink { seen.append($0) }
        desk.controller.toggle()
        await desk.settle()
        await wait(4) { desk.controller.phase == .idle }
        watch.cancel()
        let first = seen.firstIndex(of: .transcribing) ?? seen.count
        check("the pill is never taken down between recording and transcribing",
            !seen[..<first].contains(.idle) && seen.contains(.done("Pasted")), "\(seen)")
        check("what was said is pasted", desk.pasted == ["before and after the change"], "\(desk.pasted)")

        allOn(model.settings, except: [.pillMicFollows])
        desk.controller.toggle()
        check("with it off the recorder is left as in 3.0", !mic.followsChanges, "")
        desk.controller.toggle()
        await desk.settle()
        await wait(4) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func arming(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        desk.hears("the ferry leaves at seven")
        desk.controller.toggle()
        check("before the microphone delivers the pill is arming", desk.face.state == .arming && desk.controller.pill.sound.startedAt == nil, "\(desk.face.state)")
        desk.mic.emit(0.05)
        check("with the first samples it is recording, and the clock starts", desk.face.state == .recording && desk.face.started != nil, "\(desk.face.state)")
        check("quiet samples are not sound yet", desk.controller.pill.sound.voiceAt == nil, "")
        desk.mic.emit(0.6)
        check("a loud one is", desk.controller.pill.sound.voiceAt != nil, "")
        check("its buttons are finish and cancel", desk.face.actions == [.stop, .cancel], "")
        desk.pill.act(.stop)
        await desk.settle()
        check("the finish button ends it and the text is pasted", desk.pasted == ["the ferry leaves at seven"], "\(desk.pasted)")
        _ = desk.face
        check("VoiceOver heard the recording begin and end",
            desk.said.first?.hasPrefix("Recording") == true && desk.said.contains("Pasted"), "\(desk.said)")
        await wait(4) { desk.face.isHidden }
        check("afterwards the pill is hidden and waits for nothing", desk.face.isHidden && !desk.pill.isWaiting, "")

        // The same without the feature.
        only(model.settings, [])
        desk.controller.toggle()
        check("with it off the pill is recording at once", desk.face.state == .recording && desk.face.actions.isEmpty, "\(desk.face.state)")
        desk.controller.toggle()
        await desk.settle()
        await wait(4) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func endings(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        desk.hears("tell priya the roof is done")
        func ending() async -> String {
            await desk.dictate()
            var found = ""
            await wait {
                if case .done(let text) = desk.controller.phase { found = text }
                return !found.isEmpty
            }
            await desk.settle()
            return found
        }
        model.settings.cleanupEnabled = false
        model.settings.autoPaste = true
        var text = await ending()
        check("without cleanup it ends with Pasted", text == "Pasted", text)
        check("after a paste nobody can look at there is no Undo", desk.face.actions == [.fix], "\(desk.face.actions)")

        model.settings.cleanupEnabled = true
        desk.models.polish = .notDownloaded
        text = await ending()
        check("cleanup wanted but not loaded ends with Pasted as heard", text == "Pasted as heard", text)

        desk.models.polish = .ready
        desk.controller.chain.steps[.cleanup] = { draft, _ in
            var draft = draft
            draft.cleaned = "Tell Priya the roof is done."
            draft.run.cleanup = DictationRun.Cleanup.used.rawValue
            return draft
        }
        text = await ending()
        for (code, wanted) in [
            (DictationRun.Cleanup.clean.rawValue, "Pasted"), (DictationRun.Cleanup.snippet.rawValue, "Pasted"), (DictationRun.editedCleanup, "Pasted"),
            (DictationRun.Cleanup.unsaid.rawValue, "Pasted as heard"), (DictationRun.skippedCleanup, "Pasted as heard"), (CleanupRefusal.swearing.rawValue, "Pasted as heard"),
        ] {
            let said = PillWords.ending(pasted: true, wantedPaste: true, cleanup: code, cleanupWanted: true)
            check("cleanup that ended with \(code) is called \(wanted)", said == wanted, said)
        }
        check("cleaned ends with Pasted, and What I said is offered", text == "Pasted" && desk.face.actions == [.whatISaid, .fix], "\(text) \(desk.face.actions)")
        desk.pill.act(.whatISaid)
        check("What I said copies what was heard when the field cannot be looked at",
            desk.clipboard == "tell priya the roof is done", desk.clipboard)

        desk.canPaste = false
        text = await ending()
        check("when it cannot paste it says where to press Command-V", text == "Copied. Press ⌘V", text)
        desk.canPaste = true
        model.settings.autoPaste = false
        text = await ending()
        check("copy only ends with Copied", text == "Copied", text)
        model.settings.autoPaste = true

        desk.mic.usedChosenMicrophone = false
        desk.controller.toggle()
        check("a missing chosen microphone is said at the start", desk.face.note?.hasPrefix("Chosen microphone not found") == true, desk.face.note ?? "none")
        desk.controller.toggle()
        var last = ""
        await wait {
            if case .done(let text) = desk.controller.phase { last = text }
            return !last.isEmpty
        }
        check("and the end says what happened to the text", last == "Pasted", last)
        await desk.settle()

        only(model.settings, [])
        desk.controller.toggle()
        desk.controller.toggle()
        var old = ""
        await wait {
            if case .notice(let text) = desk.controller.phase { old = text }
            return !old.isEmpty
        }
        check("with it off the missing microphone is said at the end, as in 3.0", old == "Chosen microphone not found. Used the default.", old)
        desk.mic.usedChosenMicrophone = true
        await desk.settle()
        await wait(4) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func escape(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = true
        desk.models.polish = .ready
        desk.hears("um the ferry leaves at seven")
        var isCleaning = false
        desk.controller.chain.steps[.cleanup] = { draft, tools in
            tools.onPolishing()
            isCleaning = true
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            var draft = draft
            if !Task.isCancelled { draft.cleaned = "The ferry leaves at seven." }
            return draft
        }
        PillFace.offerAfter = 0.3
        defer { PillFace.offerAfter = 3 }
        await desk.dictate()
        await wait { isCleaning }
        check("the pill says Cleaning up", desk.face.state == .cleaning && desk.face.note == nil, "\(desk.face.state)")
        await pause(0.4)
        check("after a while it offers Escape", desk.face.note == PillWords.escAsHeard, desk.face.note ?? "none")
        let started = Date()
        desk.controller.cancel()
        await desk.settle()
        let item = desk.store.items.first
        check("Escape after the offer pastes the text as heard, at once",
            desk.pasted == ["um the ferry leaves at seven"] && Date().timeIntervalSince(started) < 2, "\(desk.pasted)")
        check("it ends with Pasted as heard, and the numbers say skipped",
            desk.store.runs[item?.id ?? ""]?.cleanup == "skipped" && item?.status == .done && item?.cleanText == nil, "\(desk.store.runs[item?.id ?? ""]?.cleanup ?? "none")")

        // Two in line: Escape takes the first, the second goes on.
        isCleaning = false
        desk.pasted = []
        await desk.dictate()
        await wait { isCleaning }
        await desk.dictate()
        check("a second one waits behind it", desk.controller.pill.finishing == 1, "\(desk.controller.pill.finishing)")
        desk.pill.act(.pasteAsHeard)
        await wait { desk.pasted.count == 1 }
        check("the button does the same as Escape", desk.pasted.count == 1, "")
        await wait(8) { !desk.controller.isBusy }
        check("and the next dictation is still cleaned and pasted", desk.pasted.count == 2 && desk.pasted.last == "The ferry leaves at seven.", "\(desk.pasted)")

        isCleaning = false
        desk.pasted = []
        await desk.dictate()
        await wait { isCleaning }
        desk.controller.cancel()
        await desk.settle()
        check("a quick Escape, before the offer, stops the work and pastes nothing", desk.pasted.isEmpty && desk.store.items.first?.status == .done, "\(desk.pasted)")
        await wait(4) { desk.controller.phase == .idle }

        allOn(model.settings, except: [.pillSkipCleanup])
        isCleaning = false
        desk.pasted = []
        await desk.dictate()
        await wait { isCleaning }
        await pause(0.4)
        desk.controller.cancel()
        await desk.settle()
        check("with it off Escape stops the work and pastes nothing, as before", desk.pasted.isEmpty && desk.store.items.first?.status == .done, "\(desk.pasted)")
        await wait(4) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func cancelling(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        desk.hears("book the ferry before friday")

        desk.controller.toggle()
        desk.mic.emit(0.6)
        await pause(0.5)
        desk.controller.cancel()
        check("a short recording is cancelled by one Escape", !desk.controller.isRecording && desk.store.items.first?.error == "Cancelled", "")
        check("the pill offers Undo", desk.face.state == .notice("Cancelled") && desk.face.actions == [.undoCancel] && desk.controller.canUndoCancel, "\(desk.face.state)")
        desk.pill.act(.undoCancel)
        await desk.settle()
        check("Undo brings it back and pastes it", desk.pasted == ["book the ferry before friday"] && desk.store.items.first?.status == .done, "\(desk.pasted)")
        check("and it can be undone only once", !desk.controller.canUndoCancel, "")

        // More than half a minute: here, more than nothing.
        DictationController.asksAfter = -1
        desk.pasted = []
        desk.controller.toggle()
        desk.mic.emit(0.6)
        await pause(0.5)
        desk.controller.cancel()
        check("Escape on a long recording asks first, and goes on recording",
            desk.controller.isRecording && desk.face.actions == [.yes, .no], "\(desk.face.state)")
        desk.pill.act(.no)
        check("Keep going takes the question away", desk.controller.isRecording && desk.face.state == .recording, "\(desk.face.state)")
        desk.controller.cancel()
        desk.controller.cancel()
        check("a second Escape cancels", !desk.controller.isRecording && desk.store.items.first?.error == "Cancelled", "")
        await wait(8) { desk.controller.phase == .idle }

        allOn(model.settings, except: [.pillCancelCare])
        desk.controller.toggle()
        await pause(0.5)
        desk.controller.cancel()
        check("with it off one Escape cancels whatever the length, with nothing to undo",
            !desk.controller.isRecording && !desk.controller.canUndoCancel && desk.face.actions.isEmpty, "")
        DictationController.asksAfter = 30
        await wait(4) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func early(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        desk.hears("first words after launch")
        desk.models.speech = .loading
        desk.controller.hotkeyDown()
        desk.mic.emit(0.6)
        check("speaking before the speech model has loaded records", desk.controller.isRecording, "")
        check("the pill says so", desk.controller.pill.note == PillWords.stillLoading, desk.controller.pill.note ?? "none")
        await pause(0.4)
        desk.controller.hotkeyUp()
        await pause(0.5)
        check("nothing is pasted before the model is there", desk.pasted.isEmpty && desk.controller.isBusy, "")
        desk.models.speech = .ready
        await desk.settle()
        check("it is written out a moment later", desk.pasted == ["first words after launch"], "\(desk.pasted)")

        allOn(model.settings, except: [.pillEarlySpeech])
        desk.models.speech = .loading
        desk.controller.hotkeyDown()
        check("with it off the press is refused, as in 3.0", !desk.controller.isRecording, "")
        desk.controller.hotkeyUp()
        desk.models.speech = .ready
        await wait(4) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func short(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        desk.mic.seconds = 0.2
        await desk.dictate()
        await pause(0.4)
        check("a recording that came out too short says so", desk.controller.phase == .notice(PillWords.tooShort) && desk.store.items.isEmpty, "\(desk.controller.phase)")
        await wait(5) { desk.controller.phase == .idle }

        desk.mic.seconds = nil
        desk.mic.isLoud = false
        desk.hears("")
        await desk.dictate()
        await wait { if case .notice = desk.controller.phase { return true } else { return false } }
        check("a recording without sound says Heard no sound, as a problem", desk.face.state == .problem(PillWords.tooQuiet) && desk.face.actions.isEmpty, "\(desk.face.state)")
        await desk.settle()
        await wait(5) { desk.controller.phase == .idle }

        desk.mic.isLoud = true
        await desk.dictate()
        await wait { if case .notice = desk.controller.phase { return true } else { return false } }
        check("one with sound but no words offers Try again", desk.face.state == .problem(PillWords.didNotCatch) && desk.face.actions == [.tryAgain], "\(desk.face.state)")
        check("the recording is kept for it", desk.store.items.first?.audioFile != nil && desk.store.items.first?.status == .failed, "")
        await wait(5) { desk.controller.phase == .idle }

        // Two single taps in a row.
        for _ in 0..<2 {
            desk.controller.hotkeyDown()
            await pause(0.05)
            desk.controller.hotkeyUp()
            await pause(0.6)
        }
        check("two single taps in a row are told how to start", desk.controller.phase == .notice(PillWords.holdOrTapTwice), "\(desk.controller.phase)")
        await wait(5) { desk.controller.phase == .idle }

        allOn(model.settings, except: [.pillShortSays])
        desk.mic.seconds = 0.2
        await desk.dictate()
        await pause(0.4)
        check("with it off a short one vanishes without a word, as in 3.0", desk.controller.phase == .idle, "\(desk.controller.phase)")
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func handsFree(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        desk.hears("a long thought")
        (DictationController.handsFreeAsks, DictationController.handsFreeStops) = (0.3, 1.2)
        desk.controller.toggle()
        desk.mic.emit(0.6)
        await pause(0.4)
        desk.mic.emit(0.05)
        check("hands-free that hears nothing for a long time asks", desk.face.state == .asking(PillWords.stillThere) && desk.face.actions == [.stop, .no], "\(desk.face.state)")
        desk.mic.emit(0.6)
        check("a voice answers it", desk.face.state == .recording, "\(desk.face.state)")
        await pause(0.4)
        desk.mic.emit(0.05)
        desk.pill.act(.no)
        check("so does Keep going", desk.face.state == .recording && desk.controller.isRecording, "\(desk.face.state)")
        await pause(1.3)
        desk.mic.emit(0.05)
        await desk.settle()
        check("after still more silence it stops and delivers what was said", desk.pasted == ["a long thought"], "\(desk.pasted)")

        desk.controller.hotkeyDown()
        desk.mic.emit(0.6)
        await pause(0.5)
        desk.mic.emit(0.05)
        check("a held key is never asked", desk.face.state == .recording, "\(desk.face.state)")
        desk.controller.hotkeyUp()
        await desk.settle()
        (DictationController.handsFreeAsks, DictationController.handsFreeStops) = (60, 180)
        await wait(4) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func sounds(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        model.settings.playSounds = true
        defer { model.settings.playSounds = false }
        PillSounds.played = []
        desk.hears("one")
        await desk.dictate(holding: 0.6)
        await desk.settle()
        check("a dictation sounds start, then finished", PillSounds.played == [.start, .finished], "\(PillSounds.played)")
        PillSounds.played = []
        desk.controller.toggle()
        await pause(0.5)
        desk.controller.cancel()
        check("a cancel has its own sound", PillSounds.played.last == .cancelled, "\(PillSounds.played)")
        PillSounds.played = []
        desk.hears("")
        await desk.dictate(holding: 0.6)
        await desk.settle()
        check("nothing heard has its own sound", PillSounds.played.last == .failed, "\(PillSounds.played)")
        let waves = PillSound.allCases.map { PillSounds.wave(PillSounds.notes($0)) }
        check("the four soft sounds are four different sounds", Set(waves).count == 4 && waves.allSatisfy { $0.count > 2_000 }, "")
        check("the four classic sounds are four different sounds", Set(PillSound.allCases.map(PillSounds.classic)).count == 4, "")
        model.settings[.soundSet] = .none
        PillSounds.played = []
        await desk.dictate(holding: 0.6)
        await desk.settle()
        check("None is silent", PillSounds.played.isEmpty, "\(PillSounds.played)")
        model.settings.reset(.soundSet)
        await wait(4) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    // MARK: The panel

    private static func panel(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        desk.hears("nothing")
        let hud = HUDController(controller: desk.controller, settings: model.settings, offscreen: true)
        let window = hud.window
        check("the pill is a panel that cannot take the keyboard",
            !window.canBecomeKey && !window.canBecomeMain && window.styleMask.contains(.nonactivatingPanel), "")
        check("at rest it is not on screen", !window.isVisible, "")
        desk.controller.toggle()
        desk.mic.emit(0.6)
        await wait(3) { window.isVisible && window.frame.width > 80 }
        check("it shows for a recording, as large as the pill", window.isVisible && window.frame.width > 80 && window.frame.width < 420, "\(window.frame.size)")
        let before = window.frame
        hud.mouseLocation = { NSPoint(x: hud.pillFrame.midX, y: hud.pillFrame.midY) }
        await wait(3) { window.frame.width != before.width }
        check("pointing at it changes \"Tap to finish\" into its buttons, and the panel follows",
            window.frame.width != before.width && hud.model.face.actions == [.stop, .cancel], "\(before.width) to \(window.frame.width)")

        // A click on the last button, Cancel, without the panel becoming key.
        let point = NSPoint(x: window.frame.width - PillView.margin - 16 - 12, y: window.frame.height / 2)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            {
                window.sendEvent(event)
            }
            await pause(0.1)
        }
        await wait(3) { !desk.controller.isRecording }
        check("a click on Cancel cancels, and the panel still has no keyboard", !desk.controller.isRecording && !window.isKeyWindow, "")
        // "Cancelled" with its Undo is showing, and nothing happens: nothing may be drawn either.
        func used() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        }
        await pause(0.5)
        let start = used()
        await pause(1.5)
        let share = (used() - start) / 1.5
        check("a pill that shows and waits uses next to no processor", window.isVisible && share < 0.05, String(format: "%.1f %% of one core", share * 100))
        print("NOTE  pill at rest: \(String(format: "%.1f", share * 100)) % of one core while showing, in this build")
        hud.mouseLocation = { .zero }
        await wait(10) { !window.isVisible }
        check("when all is over it is gone again, and nothing is waited for", !window.isVisible && !hud.model.isWaiting, "")
        try? FileManager.default.removeItem(at: desk.file)
    }

    private static func menu(_ model: AppModel, _ check: SafetyTests.Check) {
        var item = Dictation(id: "menu", createdAt: Date(timeIntervalSinceNow: -120))
        item.rawText = "book the ferry before friday and tell priya about the roof"
        item.targetApp = "Mail"
        check("a recent dictation is cut at 48 characters", MenuWords.preview(item).count == 49 && MenuWords.preview(item).hasSuffix("\u{2026}"), MenuWords.preview(item))
        check("under it are the time and the app", MenuWords.detail(item).hasSuffix(", Mail") && MenuWords.detail(item).count > 8, MenuWords.detail(item))
        let models = ModelStatus()
        models.speech = .ready
        models.polish = .loading
        check("the menu says what a model is doing when it is not ready",
            MenuWords.modelLines(models, cleanupWanted: true) == ["Cleanup model: loading"] && MenuWords.modelLines(models, cleanupWanted: false).isEmpty, "")
        models.polish = .ready
        check("and nothing when all are", MenuWords.modelLines(models, cleanupWanted: true).isEmpty, "")
    }

    // MARK: Words while talking

    private static func agreement(_ check: SafetyTests.Check) {
        var words = WordAgreement()
        words.take([("the", 0.3), ("ferry", 0.7), ("leaves", 1.1)], end: 1.5)
        check("words heard once are not sure yet", words.sure.isEmpty && words.open == ["the", "ferry", "leaves"], "")
        words.take([("The", 0.3), ("ferry", 0.7), ("leaves", 1.1), ("at", 1.6), ("seven", 2.0)], end: 2.5)
        check("words two passes agree on, a second back, are sure", words.sure == ["The", "ferry", "leaves"] && words.open == ["at", "seven"], "\(words.sure)")
        check("the next pass listens from the last sure word", words.from == 1.1, "\(words.from)")
        words.take([("at", 1.6), ("eleven", 2.1), ("today", 2.8)], end: 3.5)
        check("a word that changed stays open", words.sure.last == "at" && words.open == ["eleven", "today"], "\(words.open)")
        let shown = words.shown()
        check("sure words are shown as sure, the rest dimmer",
            shown.map(\.text) == ["The", "ferry", "leaves", "at", "eleven", "today"] && shown.map(\.isSure) == [true, true, true, true, false, false], "")
        check("only the last words are shown", words.shown(limit: 2).map(\.text) == ["eleven", "today"], "")

        var long = WordAgreement()
        long.take((0..<26).map { ("a\($0)", Double($0) * 0.5 + 0.5) }, end: 13)
        check("a stretch that grows too long is cut, so a pass stays short", long.from >= 8.5 && long.open.count <= 9, "\(long.from) \(long.open.count)")
    }

    /// A microphone that can be read while it records.
    final class LiveMic: Mic, MicrophoneReporting {
        var microphoneName: String? = "Desk Microphone"
        var onChange: ((MicrophoneChange) -> Void)?
        var followsChanges = false
        var nextMicrophone: (inout Set<String>) -> String? = { _ in "" }
        private var opened = Date()

        override func start(writer: AudioJournalWriter?, microphone: String) throws {
            try super.start(writer: writer, microphone: microphone)
            opened = Date()
        }

        func soFar(from first: Int) -> (part: [Float], count: Int) {
            let count = Int(Date().timeIntervalSince(opened) * 16_000) + 16_000
            return ([Float](repeating: 0.1, count: max(0, count - first)), count)
        }
    }

    /// The words over the pill are written like the finished text, and stay once they are right.
    private static func spelling(_ check: SafetyTests.Check) {
        let terms = ["Kubernetes", "Saoirse", "Claude Code"].map { VocabularyTerm(text: $0) }
        var spelling = LiveSpelling(names: NameFinder(terms: terms), place: .code, spellings: terms)
        var heard = WordAgreement()
        func pass(_ text: String, sure: Float = 0.6, end: Double? = nil) -> [LiveWord] {
            let words = text.split(separator: " ").map(String.init)
            let from = heard.from
            heard.take(words.enumerated().map { ($1, from + Double($0 + 1) * 0.3) }, sureness: words.map { _ in sure }, end: end ?? from + Double(words.count) * 0.3)
            return spelling.shown(heard)
        }
        func text(_ words: [LiveWord]) -> String { words.map(\.text).joined(separator: " ") }
        let first = text(pass("move it to kubernetis and"))
        check("a Directory word shows right while talking", first == "move it to Kubernetes and", first)
        // The same words, and the model is sure of them now: the name does not go away again.
        let second = text(pass("move it to kubernetis and open", sure: 0.99))
        check("and a word that was right stays when the model changes its mind", second == "move it to Kubernetes and open", second)
        _ = pass("we run Kubernetes here", sure: 0.9)
        let third = text(pass("we run kubernetis here now", sure: 0.99))
        check("also one the model had heard right by itself", third.hasSuffix("we run Kubernetes here now"), third)
        heard = WordAgreement()
        spelling = LiveSpelling(names: NameFinder(terms: terms), place: .code, spellings: terms)
        _ = pass("open index dot")
        let file = pass("open index dot ts and then")
        check("spoken symbols show as they are typed", text(file) == "open index.ts and then", text(file))
        // Long enough that the first words are out of sight and out of the look.
        heard = WordAgreement()
        var last: [LiveWord] = []
        var moved = 0
        for index in 0..<60 {
            let before = last.filter(\.isSure).map(\.text)
            heard.take([("ask", Double(index)), ("saoirsa", Double(index) + 0.3), ("\(100 + index)", Double(index) + 0.6)], sureness: [1, 0.6, 1], end: Double(index) + 2)
            heard.take([("ask", Double(index)), ("saoirsa", Double(index) + 0.3), ("\(100 + index)", Double(index) + 0.6)], sureness: [1, 0.6, 1], end: Double(index) + 2)
            last = spelling.shown(heard)
            let now = last.filter(\.isSure).map(\.text)
            // The words of before that are still in sight stand there as they did.
            let kept = Array(before.suffix(min(before.count, 37)))
            if !kept.isEmpty, !now.indices.contains(where: { Array(now[$0...].prefix(kept.count)) == kept }) { moved += 1 }
        }
        check("words that are settled never change, however long somebody talks", moved == 0 && last.count == 40 && !last.contains { $0.text == "saoirsa" }, "\(moved) \(last.count)")
    }

    private static func live(_ model: AppModel, _ check: SafetyTests.Check) async {
        spelling(check)
        guard let desk = try? Desk(model, mic: LiveMic()) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        desk.hears("the ferry leaves at seven", after: 0.5)
        let live = desk.controller.liveWords
        (live.every, live.firstAfter) = (0.1, 0.1)
        var isHot = false
        live.isHot = { isHot }
        // One word for every 0.2 s of sound, always the same ones.
        var heardAfterStop = 0
        live.hear = { samples in
            if !desk.controller.isRecording { heardAfterStop += 1 }
            let count = Int(Double(samples.count) / 16_000 / 0.2)
            return (0..<count).map { ("w\($0)", Double($0 + 1) * 0.2, Float(1)) }
        }
        desk.controller.hotkeyDown()
        desk.mic.emit(0.6)
        check("the microphone in use is named", desk.controller.pill.microphone == "Desk Microphone", "")
        await wait(4) { desk.controller.pill.live.contains { $0.isSure } }
        await pause(0.4)
        let during = desk.face
        check("words show while talking, some sure and the newest not",
            during.live.contains { $0.isSure } && during.live.last?.isSure == false, "\(during.live.count)")
        desk.controller.hotkeyUp()
        await wait { desk.controller.phase == .transcribing }
        let after = desk.face
        check("they stay still while the recording is finished", after.state == .transcribing && !after.live.isEmpty, "\(after.state)")
        let passes = live.passes
        await desk.settle()
        check("no pass starts once the key is up", live.passes == passes && heardAfterStop == 0, "\(live.passes) \(passes)")
        check("what is pasted comes from the full pass, not from the words shown", desk.pasted == ["the ferry leaves at seven"], "\(desk.pasted)")
        check("when it ends the words are gone", desk.controller.pill.live.isEmpty, "")
        await wait(4) { desk.controller.phase == .idle }

        isHot = true
        desk.controller.hotkeyDown()
        desk.mic.emit(0.6)
        await pause(0.5)
        check("a hot Mac makes no passes", live.passes == 0 && live.skipped > 0 && desk.controller.pill.live.isEmpty, "\(live.passes) \(live.skipped)")
        desk.controller.hotkeyUp()
        await desk.settle()
        isHot = false

        allOn(model.settings, except: [.pillLiveWords])
        desk.controller.hotkeyDown()
        desk.mic.emit(0.6)
        await pause(0.5)
        check("with it off nothing is heard along the way", desk.controller.pill.live.isEmpty && desk.face.live.isEmpty, "")
        desk.controller.hotkeyUp()
        await desk.settle()
        await wait(4) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    // MARK: Edit by voice

    private static func editChecks(_ check: SafetyTests.Check) {
        let text = "The ferry leaves at seven from the old harbor, and Priya has the 14 tickets."
        var context = DictationContext()
        check("nothing selected, nothing to act on", VoiceEdit.target(in: context) == .nothing, "")
        context.selection = text
        check("a selection is something to act on", VoiceEdit.target(in: context) == .text(text), "")
        for field in [FieldKind.secure, .search, .notText] {
            context.field = field
            check("a selection in a \(field) field is left alone", VoiceEdit.target(in: context) == .nothing, "")
        }
        context.field = .text
        check("one in a text field counts", VoiceEdit.target(in: context) == .text(text), "")
        context.selection = String(repeating: "word ", count: 1_300)
        check("more than 6,000 characters is too long", VoiceEdit.target(in: context) == .tooLong, "")

        for said in ["shorter", "make it a list", "translate to Italian", "fix the name to Kedi", "make this sound more formal please"] {
            check("\"\(said)\" is an instruction", VoiceEdit.kind(of: said) == .instruction, "")
        }
        check("the better sentence is not an instruction",
            VoiceEdit.kind(of: "the ferry leaves at eight from the new harbor and priya has the 14 tickets") == .replacement, "")

        func refusal(_ output: String, said: String, original: String = text) -> VoiceEdit.Refusal? {
            if case .failure(let refusal) = VoiceEdit.check(output, job: .edit(original), said: said) { return refusal }
            return nil
        }
        check("a changed number is refused", refusal("The ferry leaves at seven from the old harbor, and Priya has the 15 tickets.", said: "make it formal") == .numbers, "")
        check("unless a number was said", refusal("The ferry leaves at seven from the old harbor, and Priya has the 15 tickets.", said: "make it 15 tickets") == nil, "")
        check("a name that went missing is refused", refusal("The ferry departs at seven from the old harbor, and she has the 14 tickets.", said: "make it formal") == .names, "")
        check("a shorter text may leave things out", refusal("The ferry leaves at seven.", said: "shorter") == nil, "")
        check("but may not invent a number", refusal("The ferry leaves at 7:30.", said: "shorter") == .numbers, "")
        let rude = "this fucking roof leaks again"
        check("swearing that went missing is refused", refusal("This roof leaks again.", said: "fix the grammar", original: rude) == .swearing, "")
        check("unless that was asked for", refusal("This roof leaks again.", said: "make it polite", original: rude) == nil, "")
        check("a shorter text keeps it too", refusal("This roof leaks.", said: "shorter", original: rude) == .swearing, "")
        check("and \"keep the swearing\" does not switch the check off",
            refusal("This roof leaks again, sadly.", said: "friendlier but keep the swearing", original: rude) == .swearing, "")
        check("an answer instead of the text is refused", refusal("Sure, here is the shorter version: The ferry leaves at seven.", said: "shorter") == .chatter, "")
        check("an empty answer is refused", refusal("  ", said: "shorter") == .empty, "")
        check("the text handed back as it was is refused", refusal(text, said: "make it friendlier") == .unchanged, "")
        check("so is one with a single word changed, when another tone was asked for",
            refusal(text.replacingOccurrences(of: "old harbor", with: "harbor"), said: "make it sound casual") == .unchanged, "")
        check("a small change is fine when a small change was asked for",
            refusal(text.replacingOccurrences(of: "seven", with: "eight"), said: "change seven to eight") == nil, "")
        check("a failed check tells the model what to do better, once", VoiceEdit.hint(for: .swearing) != nil && VoiceEdit.hint(for: .notLoaded) == nil, "")
        let dashed = try? VoiceEdit.check("The ferry \u{2014} the old one \u{2014} leaves at seven.", job: .edit(text), said: "shorter").get()
        check("long dashes never come through", dashed == "The ferry, the old one, leaves at seven.", dashed ?? "none")
        check("numbers are read with their separators", VoiceEdit.numbers(in: "1,200 people, 3.5 hours, the 14th") == ["1200", "35", "14"], "\(VoiceEdit.numbers(in: "1,200 people, 3.5 hours, the 14th"))")
        check("names are capitalized words inside a sentence", VoiceEdit.names(in: text) == ["priya"], "\(VoiceEdit.names(in: text))")
        check("the prompt holds the text and what was said, apart",
            VoiceEdit.prompt(.edit("abc"), said: "shorter") == "<text>\nabc\n</text>\n<instruction>\nshorter\n</instruction>", "")
    }

    private static func editing(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        defer { model.settings.reset(.editPreview) }
        check("the result of an edit is shown first unless the owner says otherwise", model.settings[.editPreview], "")
        model.settings[.editPreview] = false
        let selection = "Book the ferry, tell Priya about the roof, order 14 poles."
        let app = LandingTests.App()
        EditTests.connect(desk, app)
        app.select(selection)
        var prompts: [String] = []
        var answer = "- Book the ferry\n- Tell Priya about the roof\n- Order 14 poles"
        desk.controller.editModel = { _, prompt, _, _ in
            prompts.append(prompt)
            return answer
        }
        desk.hears("make it a list")
        desk.controller.hotkeyDown()
        desk.mic.emit(0.6)
        await wait(2) { desk.controller.pill.selectedWords != nil }
        await pause(0.4)
        check("with text selected the pill says how much", desk.face.chip == "11 words selected", desk.face.chip ?? "none")
        desk.controller.hotkeyUp()
        await desk.settle()
        var item = desk.store.items.first
        check("what was said is carried out and the result pasted over the selection", app.view.string == answer, app.view.string)
        check("the model got the selection and the instruction", prompts.first?.contains(selection) == true && prompts.first?.contains("make it a list") == true, "")
        check("History keeps what was said, the result and the text that was replaced",
            item?.rawText == "make it a list" && item?.cleanText == answer && desk.store.editOriginal(of: item?.id ?? "") == selection, "")
        check("the numbers say edit, and hold no words", desk.store.runs[item?.id ?? ""]?.cleanup == "edit", "")
        let reopened = try? Store(vault: model.vault, url: desk.file)
        check("the replaced text is there after a restart", reopened?.items.first?.replacedText == selection, "")
        let found = await desk.store.index.search("poles Priya roof")?.hits ?? []
        check("search finds the dictation by the text it replaced", found.contains { $0.itemID == item?.id }, "\(found.count)")
        let backup = Paths.root.appendingPathComponent("pill-backup-\(UUID().uuidString).sqlite")
        try? desk.store.snapshot(to: backup)
        let restored = try? Store(vault: model.vault, url: backup)
        check("a backup holds it", restored?.items.first?.replacedText == selection, "")
        try? FileManager.default.removeItem(at: backup)
        if let id = item?.id { desk.controller.repolish(id) }
        await desk.settle()
        check("Clean Up Again leaves the result of an edit alone", desk.store.items.first?.cleanText == answer, "")
        await wait(5) { desk.controller.phase == .idle }
        let bytes = [desk.file, URL(fileURLWithPath: desk.file.path + "-wal")].compactMap { try? Data(contentsOf: $0) }
        check("the replaced text is sealed on disk", !bytes.contains { $0.range(of: Data("tell Priya about the roof".utf8)) != nil }, "")
        if let id = item?.id { desk.store.delete(id) }
        check("it goes away with its dictation", desk.store.editOriginal(of: item?.id ?? "") == nil, "")

        // An answer that fails the checks replaces nothing.
        app.select(selection)
        prompts = []
        answer = "- Book the ferry\n- Tell Priya about the roof\n- Order 15 poles"
        await desk.dictate()
        await desk.settle()
        check("the model gets one more try, told what was wrong", prompts.count == 2 && prompts.last?.contains("Keep every number") == true, "\(prompts.count)")
        item = desk.store.items.first
        check("an edit that fails its checks pastes nothing, and what was said stays in History",
            app.view.string == selection && item?.rawText == "make it a list" && item?.cleanText == nil && desk.store.runs[item?.id ?? ""]?.cleanup == "edit.numbers",
            "\(app.view.string) \(desk.store.runs[item?.id ?? ""]?.cleanup ?? "none")")
        await wait(5) { desk.controller.phase == .idle }

        // The better sentence is simply a dictation over the selection.
        answer = "should not be used"
        prompts = []
        desk.hears("book the ferry tell priya about the roof and order 16 poles")
        await desk.dictate()
        await desk.settle()
        check("the better sentence replaces the selection as it was said", app.view.string == "book the ferry tell priya about the roof and order 16 poles" && prompts.isEmpty, app.view.string)
        check("and History keeps what it covered", desk.store.items.first?.replacedText == selection && desk.controller.canRedo(desk.store.items[0]), "")

        // Shown first.
        app.select(selection)
        answer = "- Book the ferry\n- Tell Priya about the roof\n- Order 14 poles"
        model.settings[.editPreview] = true
        var offer: VoiceEditOffer?
        desk.controller.onEditPreview = { offer = $0 }
        desk.hears("make it a list")
        await desk.dictate()
        await desk.settle()
        check("with the preview on nothing is pasted until it is accepted", app.view.string == selection && offer?.result == answer && offer?.original == selection, app.view.string)
        if let offer { desk.controller.acceptEdit(offer) }
        await wait { app.view.string == answer }
        check("Accept pastes it", app.view.string == answer, app.view.string)
        await desk.settle()
        answer = "1. Book the ferry\n2. Tell Priya about the roof\n3. Order 14 poles"
        var next: VoiceEditOffer?
        if let offer { next = await desk.controller.retryEdit(offer) }
        check("Retry asks for another version and says which one was not wanted",
            next?.result == answer && prompts.last?.contains("<earlier>") == true, next?.result ?? "none")
        model.settings[.editPreview] = false
        await wait(5) { desk.controller.phase == .idle }

        // Escape during an edit must not paste the instruction over the selection.
        app.select(selection)
        var isEditing = false
        desk.controller.editModel = { _, _, _, _ in
            isEditing = true
            try await Task.sleep(nanoseconds: 3_000_000_000)
            return answer
        }
        await desk.dictate()
        await wait { isEditing }
        desk.controller.cancel()
        await desk.settle()
        check("Escape during an edit pastes nothing", app.view.string == selection, app.view.string)
        await wait(5) { desk.controller.phase == .idle }

        // A draft: nothing selected, its own key.
        OutputService.outlet.landing = nil
        desk.controller.contextSource = { ContextReader.read(DictationContext(appName: "Mail"), app: nil, sources: []) }
        prompts = []
        desk.controller.editModel = { instructions, prompt, _, _ in
            prompts.append(instructions + prompt)
            return "I will be ten minutes late."
        }
        desk.hears("tell them i am ten minutes late")
        desk.controller.startHeld(for: .draft)
        desk.mic.emit(0.6)
        await pause(0.4)
        check("the key for a draft finishes on its release", desk.controller.finishHeld(), "")
        await desk.settle()
        check("a draft is written from what was asked and pasted at the cursor",
            desk.pasted == ["I will be ten minutes late."] && prompts.first?.contains("<request>") == true, "\(desk.pasted)")
        desk.pasted = []
        await desk.dictate()
        await desk.settle()
        check("the next dictation is a plain one again", desk.pasted == ["tell them i am ten minutes late"], "\(desk.pasted)")

        // Off: a selection changes nothing.
        allOn(model.settings, except: [.editByVoice])
        EditTests.connect(desk, app)
        app.select(selection)
        prompts = []
        desk.hears("make it a list")
        await desk.dictate()
        await desk.settle()
        check("with it off the words are pasted as said, selection or not", app.view.string == "make it a list" && prompts.isEmpty && desk.controller.pill.selectedWords == nil, app.view.string)
        await wait(5) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }

    // MARK: Quick notes

    private static func notes(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let desk = try? Desk(model) else { return check("a pill desk", false, "") }
        allOn(model.settings)
        model.settings.cleanupEnabled = false
        desk.hears("the pergola needs a second coat of paint")
        desk.controller.startHeld(for: .note)
        desk.mic.emit(0.6)
        await pause(0.4)
        check("holding the note key records", desk.controller.isRecording, "")
        desk.controller.finishHeld()
        var said = ""
        await wait {
            if case .done(let text) = desk.controller.phase { said = text }
            return !said.isEmpty
        }
        await desk.settle()
        var notes = desk.store.quickNotes()
        check("what was said is in a fresh note, and nothing was pasted",
            notes.map(\.text) == ["the pergola needs a second coat of paint"] && desk.pasted.isEmpty && said == "Added to a note", "\(notes.map(\.text)) \(said)")
        desk.controller.startHeld(for: .note)
        await pause(0.05)
        check("a tap on the note key records nothing", !desk.controller.finishHeld() && !desk.controller.isRecording && desk.store.items.count == 1, "")

        let book = QuickNoteBook(store: desk.store)
        check("the window opens on the newest note", book.current?.text == "the pergola needs a second coat of paint", "")
        book.fresh()
        check("an empty note is not kept", desk.store.quickNotes().count == 1, "")
        book.text = "Harborline invoice is due on Friday"
        book.flush()
        notes = desk.store.quickNotes()
        check("typing into a note saves it, newest first", notes.count == 2 && notes.first?.text == "Harborline invoice is due on Friday", "\(notes.count)")
        // Every word in Sotto is searchable, a quick note's too.
        var hits = await desk.store.index.search("Harborline invoice")?.hits ?? []
        check("the app's search finds a quick note by its words",
            hits.contains { $0.source == .quickNote && $0.itemID == notes.first?.id }, "\(hits.map(\.source))")
        hits = await desk.store.index.search("pergola", filter: SearchFilter(kind: .notes))?.hits ?? []
        check("and under Notes", hits.contains { $0.source == .quickNote }, "\(hits.count)")
        hits = await desk.store.index.search("pergola", filter: SearchFilter(kind: .directory))?.hits ?? []
        check("but not under Directory", !hits.contains { $0.source == .quickNote }, "")
        book.text = "Harborline invoice is due on Monday, said Marek"
        book.flush()
        hits = await desk.store.index.search("Marek Monday")?.hits ?? []
        check("a changed note is found by its new words", hits.contains { $0.source == .quickNote }, "\(hits.count)")
        let backup = Paths.root.appendingPathComponent("pill-notes-\(UUID().uuidString).sqlite")
        try? desk.store.snapshot(to: backup)
        check("a backup holds the notes", (try? Store(vault: model.vault, url: backup))?.quickNotes().count == 2, "")
        if let first = desk.store.quickNotes().first { desk.store.deleteQuickNote(first.id) }
        hits = await desk.store.index.search("Marek Monday")?.hits ?? []
        check("a deleted note is no longer found", !hits.contains { $0.source == .quickNote } && desk.store.quickNotes().count == 1, "")
        try? desk.store.restore(from: backup)
        hits = await desk.store.index.search("Marek Monday")?.hits ?? []
        check("restoring the backup brings it back, also for search",
            desk.store.quickNotes().count == 2 && hits.contains { $0.source == .quickNote }, "\(desk.store.quickNotes().count)")
        try? FileManager.default.removeItem(at: backup)
        let again = QuickNoteBook(store: desk.store)
        book.open(again.notes.first ?? notes[0])
        book.query = "coat PAINT"
        check("search finds a note by its words", book.found.map(\.text) == ["the pergola needs a second coat of paint"], "")
        book.query = "ferry"
        check("and says nothing for words no note holds", book.found.isEmpty, "")
        book.query = ""
        let bytes = [desk.file, URL(fileURLWithPath: desk.file.path + "-wal")].compactMap { try? Data(contentsOf: $0) }
        check("notes are sealed on disk", !bytes.isEmpty && !bytes.contains { $0.range(of: Data("Harborline invoice".utf8)) != nil }, "")
        if let note = book.current {
            let copy = QuickNoteBook.forAI(note)
            check("Copy for AI says what it is and holds the whole note", copy.hasPrefix("A note of mine from ") && copy.contains(note.text), copy)
        }
        book.text = "  "
        book.flush()
        check("a note that was emptied is removed", desk.store.quickNotes().count == 1, "")
        if let note = book.notes.first { book.delete(note) }
        check("a deleted note is gone", desk.store.quickNotes().isEmpty && book.notes.isEmpty, "")
        desk.store.saveQuickNote(QuickNote(id: "kept", createdAt: Date(), updatedAt: Date(), text: "to be deleted with everything"))
        let copy = try? Store(vault: model.vault, url: desk.file)
        check("notes are there after a restart", copy?.quickNotes().map(\.id) == ["kept"], "")
        desk.store.deleteAll()
        check("Delete Everything takes the notes too", desk.store.quickNotes().isEmpty, "")
        await wait(5) { desk.controller.phase == .idle }
        try? FileManager.default.removeItem(at: desk.file)
    }
}
