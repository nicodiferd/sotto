import SwiftUI

/// Never two at once, with made-up apps, a made-up clock and made-up answers.
@MainActor
enum OnlyOneTests {
    /// A Mac with some Sottos on it.
    private final class Mac {
        var others: [OnlyOne.Other] = []
        var holder: pid_t?
        var hasLock = false
        /// Seconds until it is gone after it was asked to quit. Missing: it stays.
        var quits: [pid_t: Double] = [:]
        var answers: [Bool] = []
        var log: [String] = []
        /// So many requests get lost.
        var deafFor = 0
        private var requests = 0
        private var clock = Date(timeIntervalSince1970: 0)
        private var ends: [pid_t: Date] = [:]
        var arrives: (after: Double, OnlyOne.Other)?

        private func pass() {
            for (pid, end) in ends where clock >= end {
                others.removeAll { $0.pid == pid }
                if holder == pid { holder = nil }
                ends[pid] = nil
            }
            if let next = arrives, clock.timeIntervalSince1970 >= next.after {
                others.append(next.1)
                arrives = nil
            }
        }

        var world: OnlyOne.World {
            .init(
                others: { self.pass(); return self.others },
                lock: {
                    self.pass()
                    if self.holder == nil { self.hasLock = true }
                    return self.hasLock
                },
                holder: { self.holder },
                isAlive: { pid in self.pass(); return self.holder == pid || self.others.contains { $0.pid == pid } },
                quit: { pid in
                    // Asked again every few seconds.
                    if self.log.last != "quit \(pid)" { self.log.append("quit \(pid)") }
                    self.requests += 1
                    if self.requests > self.deafFor, self.ends[pid] == nil, let seconds = self.quits[pid] { self.ends[pid] = self.clock.addingTimeInterval(seconds) }
                },
                ask: { other in
                    self.log.append("ask \(other.name)")
                    return self.answers.isEmpty ? false : self.answers.removeFirst()
                },
                say: { title, _ in self.log.append("say \(title)") },
                pause: { self.clock += $0 }, now: { self.clock })
        }
        var seconds: Double { clock.timeIntervalSince1970 }
    }

    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let asked = (OnlyOne.question(old).text, StandAside.question(old, hasUnkept: true).text, StandAside.question(old).text)
        check("both questions say that captions nobody kept are lost", asked.0.contains("Captions you did not keep are lost") && asked.1.contains("deletes them") && !asked.2.contains("captions"), "")
        atLaunch(check)
        arguments(check)
        lock(check)
        await ended(check)
        rebuilt(check)
        await whileRunning(model, check)
        await handsOff(model, check)
        if let folder = SelfTest.argument(after: "--snapshot") {
            for (name, words, buttons) in [
                ("question", StandAside.question(old), ["Quit This One", "Quit the Other One"]), ("stuck", StandAside.stuck(old, inMeeting: true), ["OK"]),
            ] {
                let view = AsideView(title: words.title, text: words.text, buttons: buttons).background(Color(nsColor: .windowBackgroundColor))
                let window = SelfTest.stage(AnyView(view), size: NSSize(width: 420, height: 170), dark: false)
                await DictationTests.pause(0.5)
                SelfTest.capture(window, to: URL(fileURLWithPath: folder).appendingPathComponent("only-one-\(name).png"))
                window.orderOut(nil)
            }
        }
    }

    private static let old = OnlyOne.Other(pid: 30, version: "0.3.0")

    private static func atLaunch(_ check: SafetyTests.Check) {
        let alone = Mac()
        check("alone it starts and asks nothing", OnlyOne.mayLaunch(alone.world) && alone.log.isEmpty && alone.hasLock, "\(alone.log)")

        let refused = Mac()
        (refused.others, refused.answers) = ([old], [false])
        check("with 0.3.0 open it asks, and can stop itself",
            !OnlyOne.mayLaunch(refused.world) && refused.log == ["ask Sotto 3.0"] && refused.others == [old], "\(refused.log)")

        let slow = Mac()
        (slow.others, slow.answers, slow.quits) = ([old], [true], [30: 9])
        check("it waits until the other one is really gone",
            OnlyOne.mayLaunch(slow.world) && slow.log == ["ask Sotto 3.0", "quit 30"] && slow.others.isEmpty && slow.seconds >= 9, "\(slow.seconds) s")

        let starting = Mac()
        (starting.others, starting.answers, starting.quits, starting.deafFor) = ([old], [true], [30: 1], 2)
        check("one that is just starting is asked again", OnlyOne.mayLaunch(starting.world) && starting.seconds < 10, "\(starting.seconds) s")

        let stuck = Mac()
        (stuck.others, stuck.answers) = ([old], [true])
        check("one that does not quit is left alone, and this one stops",
            !OnlyOne.mayLaunch(stuck.world) && stuck.log == ["ask Sotto 3.0", "quit 30", "say Sotto 3.0 did not quit"] && (15..<16).contains(stuck.seconds), "\(stuck.log), \(stuck.seconds) s")

        // A new one that runs has the lock.
        let new = OnlyOne.Other(pid: 40, version: "0.4.0", knows: true)
        let second = Mac()
        (second.others, second.holder, second.answers, second.quits) = ([new], 40, [true], [40: 2])
        check("a second 0.4 asks about the one that has the lock", OnlyOne.mayLaunch(second.world) && second.log == ["ask Sotto 4.0", "quit 40"] && second.hasLock, "\(second.log)")
        let waiting = Mac()
        waiting.others = [new]
        check("one that has the lock does not ask about another that waits for it", OnlyOne.mayLaunch(waiting.world) && waiting.log.isEmpty, "\(waiting.log)")
        let unseen = Mac()
        (unseen.holder, unseen.answers, unseen.quits) = (50, [true], [50: 1])
        check("the lock counts also when macOS does not list the app", OnlyOne.mayLaunch(unseen.world) && unseen.log == ["ask Another Sotto", "quit 50"], "\(unseen.log)")

        let both = Mac()
        (both.others, both.answers, both.quits) = ([old, .init(pid: 31, version: "0.2.0")], [true, true], [30: 1, 31: 1])
        check("two old ones are asked about one after the other", OnlyOne.mayLaunch(both.world) && both.log == ["ask Sotto 3.0", "quit 30", "ask Sotto 2.0", "quit 31"], "\(both.log)")
        let late = Mac()
        (late.others, late.answers, late.quits, late.arrives) = ([old], [true, false], [30: 3], (1, .init(pid: 32, version: "0.3.0")))
        check("one that opens in the meantime is noticed", !OnlyOne.mayLaunch(late.world) && late.log == ["ask Sotto 3.0", "quit 30", "ask Sotto 3.0"], "\(late.log)")
    }

    private static func arguments(_ check: SafetyTests.Check) {
        let app = "/Applications/Sotto.app/Contents/MacOS/Sotto"
        let real = [[app], [app, "-NSDocumentRevisionsDebugMode", "YES"], [app, "-AppleLanguages", "(en)"]]
        func answer(_ arguments: String...) -> StartFlags.Answer { StartFlags.answer([app] + arguments) }
        check("what macOS and Xcode pass starts the app",
            [answer(), answer("-NSDocumentRevisionsDebugMode", "YES"), answer("-AppleLanguages", "(en)"), answer("-psn_0_12345"), answer("/tmp/a file")].allSatisfy { $0 == .start }, "")
        check("a flag nobody knows does not", answer("--hlep") == .unknown("--hlep") && answer("--only", "safety") == .unknown("--only") && answer("--help") == .help
            && answer("--learn", "--help") == .help, "")
        check("commands take their own flags, and the list names every command",
            OnlyOne.commands.allSatisfy { answer($0, "--anything") == .start } && Set(StartFlags.usage.map(\.command)) == OnlyOne.commands, "")
        let not = ["--selftest", "--meetings", "--replay", "--verdicts", "--trials", "--probe-app", "--practice", "--learn"].map { [app, $0] } + [[app, "--selftest", "--only", "safety"]]
        check("only an open app counts, not a command, a self test or the practice copy", real.allSatisfy(OnlyOne.isApp) && !not.contains(where: OnlyOne.isApp), "")
        // This very process, as macOS tells it.
        check("the arguments of a process are read as they were given", OnlyOne.arguments(of: getpid()) == CommandLine.arguments, "\(OnlyOne.arguments(of: getpid()) ?? [])")
        check("a process that is gone has none", OnlyOne.arguments(of: 999_999) == nil && !OnlyOne.isAlive(999_999) && OnlyOne.isAlive(getpid()), "")
    }

    /// A process that has ended, before anybody asked how.
    private static func ended(_ check: SafetyTests.Check) async {
        var pid: pid_t = 0
        var words: [UnsafeMutablePointer<CChar>?] = [strdup("true"), nil]
        defer { free(words[0]) }
        guard posix_spawn(&pid, "/usr/bin/true", nil, nil, &words, nil) == 0 else { return check("a process to look at", false, "") }
        let isGone = await DictationTests.wait(3) { !OnlyOne.isAlive(pid) }
        let isListed = kill(pid, 0) == 0
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        check("one that has ended does not count, although it is still listed", isGone && isListed, "")
    }

    private static func lock(_ check: SafetyTests.Check) {
        let url = Paths.root.appendingPathComponent("only/sotto.lock")
        let mine = OnlyOne.Lock.take(url)
        // Another open of the same file is what another process is to the lock.
        let other = open(url.path, O_RDWR)
        let isRefused = flock(other, LOCK_EX | LOCK_NB) != 0
        close(other)
        check("the lock is held and says by whom", mine && isRefused && OnlyOne.Lock.take(url)
            && (try? String(contentsOf: url, encoding: .utf8)) == "\(getpid())", "")
        let theirs = Paths.root.appendingPathComponent("only/theirs.lock")
        let file = open(theirs.path, O_RDWR | O_CREAT, 0o600)
        _ = flock(file, LOCK_EX)
        write(file, "77", 2)
        let before = OnlyOne.Lock.take(theirs)
        let holder = OnlyOne.Lock.holder(theirs)
        // As when it crashed: the file stays, the lock does not.
        close(file)
        check("a lock somebody else has is not taken, and one of a crash is", !before && holder == 77 && OnlyOne.Lock.take(theirs), "\(holder ?? 0)")
    }

    // MARK: While it runs

    private static func whileRunning(_ model: AppModel, _ check: SafetyTests.Check) async {
        let step = StandAside.step
        StandAside.step = 0.02
        defer {
            StandAside.step = step
            OnlyOne.isAside = false
        }
        final class Desk {
            var others: [OnlyOne.Other] = [] { didSet { alive.formUnion(others.map(\.pid)) } }
            /// Still there, whether macOS lists it or not.
            var alive: Set<pid_t> = []
            var log: [String] = []
            var busy = false
            var meeting = false
            var answers: [StandAside.Answer] = []
            var quits = true
            var asked: CheckedContinuation<StandAside.Answer, Never>?
        }
        func make(_ desk: Desk) -> StandAside {
            StandAside(.init(
                others: { desk.others }, isAlive: { desk.alive.contains($0) },
                quit: { pid in
                    if desk.log.last != "quit" { desk.log.append("quit") }
                    guard desk.quits else { return }
                    desk.others.removeAll { $0.pid == pid }
                    desk.alive.remove(pid)
                },
                letGo: { desk.log.append("let go") }, takeBack: { _ in desk.log.append("take back") }, isBusy: { desk.busy }, isInMeeting: { desk.meeting },
                ask: { _ in
                    desk.log.append("ask")
                    return desk.answers.isEmpty ? .nothing : desk.answers.removeFirst()
                },
                say: { _, inMeeting in desk.log.append(inMeeting ? "say in meeting" : "say") }, leave: { desk.log.append("leave") }))
        }
        let quiet = Desk()
        quiet.others = [.init(pid: 40, version: "0.4.0", knows: true)]
        let one = make(quiet)
        one.look()
        await DictationTests.pause(0.05)
        check("a new one that opens asks by itself: nothing happens here", quiet.log.isEmpty && !one.isAside, "\(quiet.log)")

        let desk = Desk()
        (desk.busy, desk.answers) = (true, [.quitThis])
        let two = make(desk)
        two.look()
        desk.others = [old]
        two.look()
        let first = desk.log
        two.look()
        await DictationTests.pause(0.1)
        let during = desk.log
        desk.busy = false
        await DictationTests.wait(2) { desk.log.last == "leave" }
        check("keys and microphone go at once, before anything is asked", first == ["let go"], "\(first)")
        check("this one quits only after everything is saved", during == ["let go", "ask"] && desk.log == ["let go", "ask", "leave"], "\(desk.log)")

        let back = Desk()
        (back.others, back.answers) = ([old], [.quitOther])
        let three = make(back)
        three.look()
        await DictationTests.wait(2) { back.log.last == "take back" }
        check("when the other one quits, this one goes on", back.log == ["let go", "ask", "quit", "take back"] && !three.isAside && !OnlyOne.isAside, "\(back.log)")

        let firm = Desk()
        (firm.others, firm.answers, firm.quits) = ([old], [.quitOther, .quitThis], false)
        let four = make(firm)
        four.look()
        await DictationTests.wait(4) { firm.log.last == "leave" }
        check("one that does not quit is told, and never forced", firm.log == ["let go", "ask", "quit", "say", "ask", "leave"], "\(firm.log)")

        await inMeeting(model, check) { quits in
            let desk = Desk()
            (desk.others, desk.meeting, desk.quits) = ([old], true, quits)
            let one = make(desk)
            return ({ one.look() }, { desk.log }, { desk.others = []; desk.alive = [] }, { one.isAside })
        }

        let closed = Desk()
        (closed.others, closed.answers) = ([old], [])
        let five = make(closed)
        five.look()
        closed.others = []
        five.look()
        let still = five.isAside
        closed.alive = []
        five.look()
        check("one that is quitting still counts until it is gone", still && !five.isAside, "")
        await DictationTests.pause(0.1)
        check("closing the other one by hand is answer enough", closed.log.filter { $0 != "ask" } == ["let go", "take back"], "\(closed.log)")
    }

    /// The call goes on, whatever else is opened.
    private static func inMeeting(_ model: AppModel, _ check: SafetyTests.Check, _ make: (Bool) -> (look: () -> Void, log: () -> [String], gone: () -> Void, isAside: () -> Bool)) async {
        let easy = make(true)
        easy.look()
        await DictationTests.wait(2) { easy.log().last == "take back" }
        check("during a meeting the one just opened goes, and nothing is asked", easy.log() == ["let go", "quit", "take back"], "\(easy.log())")
        let firm = make(false)
        firm.look()
        await DictationTests.wait(4) { firm.log().last == "say in meeting" }
        await DictationTests.pause(0.2)
        let kept = firm.log() == ["let go", "quit", "say in meeting"] && firm.isAside()
        firm.gone()
        firm.look()
        check("one that stays is told once, and the meeting never ends for it", kept && firm.log().last == "take back" && !firm.log().contains("leave"), "\(firm.log())")
        let old = OnlyOne.Other(pid: 30, version: "0.3.0")
        check("what is said about it is true",
            StandAside.back(from: old, inMeeting: true) == "Sotto 3.0 was closed. Your meeting is still recording" && StandAside.back(from: old, inMeeting: false) == "Sotto is listening again"
                && StandAside.stuck(old, inMeeting: true).text.contains("meeting goes on"), "")

        // The real parts: letting go does not touch a meeting, and coming back keeps it.
        let store = model.store
        let id = "only-one-meeting"
        _ = try? store.beginMeeting(id: id, micFile: "none.mic", systemFile: "none.call")
        store.updateMeeting(id) { $0.details.title = "Harbor call" }
        for name in ["finished-aside", "long-gone"] {
            _ = try? store.beginRecording(id: name, targetApp: nil, audioFile: "none")
            store.update(name) { ($0.rawText, $0.status) = ("text of \(name)", .done) }
        }
        store.update("long-gone") { $0.createdAt = Date().addingTimeInterval(-86_400) }
        // What 0.3.0 does from the list of its own start.
        try? store.db.run("UPDATE meeting SET status = 'done', mic_file = NULL, system_file = NULL WHERE id = ?", [.text(id)])
        try? store.db.run("DELETE FROM dictation WHERE id IN ('finished-aside', 'long-gone')")
        store.reload(keeping: id, since: Date())
        let meeting = store.meeting(id)
        check("a meeting that is recorded goes on after the other one was there",
            meeting?.status == .recording && meeting?.micFile == "none.mic" && meeting?.details.title == "Harbor call", "\(String(describing: meeting?.status))")
        let there = store.item("finished-aside")?.rawText
        try? store.reload()
        check("a text the other one deleted is put back, an old one is not", there == "text of finished-aside" && store.item("finished-aside") != nil && store.item("long-gone") == nil, there ?? "none")
        store.delete("finished-aside")
        store.deleteMeeting(id)
    }

    /// The app on the disk is not the one that runs.
    private static func rebuilt(_ check: SafetyTests.Check) {
        let app = Paths.root.appendingPathComponent("Rebuilt.app")
        let fm = FileManager.default
        for folder in ["Contents/MacOS"] { try? fm.createDirectory(at: app.appendingPathComponent(folder), withIntermediateDirectories: true) }
        for file in ["Contents/Info.plist", "Contents/MacOS/Sotto"] { try? Data("new".utf8).write(to: app.appendingPathComponent(file)) }
        // As a copy with its old date would look.
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: app.appendingPathComponent("Contents/Info.plist").path)
        check("an app that was put in place after a process began says nothing about it",
            !OnlyOne.isUnchanged(app, since: getpid()) && OnlyOne.isUnchanged(Bundle.main.bundleURL, since: getpid()), "")
        let folder = Paths.root.appendingPathComponent("marks", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("4".utf8).write(to: folder.appendingPathComponent("sotto-4.open"))
        OnlyOne.Lock.mark(in: folder)
        check("who knows of the lock says so itself, and only while it runs",
            OnlyOne.Lock.isMarked(getpid(), in: folder) && !OnlyOne.Lock.isMarked(4, in: folder) && !fm.fileExists(atPath: folder.appendingPathComponent("sotto-4.open").path), "")
    }

    /// Nobody there: nothing records, and nothing is pasted.
    private static func leftAlone(_ desk: DictationTests.Desk, _ check: SafetyTests.Check) async {
        var said: [String] = []
        let watch = desk.controller.$phase.sink { if case .notice(let text) = $0 { said.append(text) } }
        defer { watch.cancel() }
        await DictationTests.wait(4) { desk.controller.phase == .idle }
        desk.hears(["being worked on", "said before the lock"], after: 1)
        let (pasted, had) = (desk.pasted.count, desk.store.items.count)
        await desk.dictate()
        await DictationTests.pause(0.25)
        desk.controller.toggle()
        await DictationTests.pause(0.5)
        let was = desk.controller.isRecording && desk.controller.handsFree
        desk.controller.leftAlone(.locked)
        desk.controller.leftAlone(.asleep)
        let isOpen = desk.controller.isRecording
        await desk.settle()
        desk.controller.toggle()
        let again = desk.controller.isRecording
        check("a locked screen ends a hands-free recording at once", was && !isOpen && !again, "")
        check("what was said is in History, and nothing is pasted",
            desk.pasted.count == pasted && desk.store.items.count == had + 2 && desk.store.items.prefix(2).map(\.rawText) == ["said before the lock", "being worked on"]
                && desk.store.items.prefix(2).allSatisfy { $0.status == .done && !$0.pasted }, "\(desk.store.items.prefix(2).map(\.rawText))")
        await DictationTests.pause(1.5)
        let quiet = said.filter { $0.contains("History when") }.isEmpty
        desk.controller.isBack(from: .asleep)
        let still = said.filter { $0.contains("History when") }.isEmpty
        desk.controller.isBack(from: .locked)
        await DictationTests.wait(3) { said.contains { $0.contains("History when") } }
        check("it is said once somebody is there to read it", quiet && still && said.contains("Saved to History when the Mac was locked"), "\(said)")
        desk.hears(["back again"])
        await desk.dictate()
        await desk.settle()
        check("and then dictation works as before", desk.pasted.last?.text == "back again", "")
    }

    /// What letting go does to a dictation in progress.
    private static func handsOff(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        let saved = (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled)
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = (false, false, false, false, false)
        defer {
            (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = saved
            OutputService.outlet = OutputService.system
            OnlyOne.isAside = false
        }
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        desk.hears(["said before", "in the middle of it", "afterwards"], after: 0.2)
        await desk.dictate()
        await DictationTests.pause(0.25)
        desk.controller.hotkeyDown()
        await DictationTests.pause(0.5)
        OnlyOne.isAside = true
        desk.controller.letGo()
        let isOpen = desk.controller.isRecording
        // The key is still down: this one does not hear of its release any more.
        await desk.settle()
        check("the microphone is closed at once", !isOpen, "")
        check("what was said is saved, and what was cut short is not pasted",
            desk.store.items.map(\.rawText) == ["in the middle of it", "said before"] && desk.store.items.allSatisfy { $0.status == .done }
                && desk.pasted.map(\.text) == ["said before"], "\(desk.store.items.map(\.rawText)), \(desk.pasted.map(\.text))")
        desk.controller.hotkeyDown()
        desk.controller.toggle()
        let count = desk.store.items.count
        check("nothing records while another Sotto is open", !desk.controller.isRecording && count == 2, "\(count)")
        desk.controller.hotkeyUp()
        OnlyOne.isAside = false
        await desk.dictate()
        await desk.settle()
        check("afterwards it works again", desk.pasted.last?.text == "afterwards", "")

        // An older one may still want to hear it.
        settings.audioRetention = .untilTranscribed
        let file = "aside.sjournal"
        _ = try? desk.store.beginRecording(id: "aside", targetApp: nil, audioFile: file)
        try? Data("sound".utf8).write(to: Paths.audioFile(file))
        desk.store.update("aside") { ($0.rawText, $0.status) = ("done here", .done) }
        OnlyOne.isAside = true
        desk.controller.sweepAudio()
        let isKept = FileManager.default.fileExists(atPath: Paths.audioFile(file).path)
        OnlyOne.isAside = false
        desk.controller.sweepAudio()
        check("no recording is deleted while another Sotto is open", isKept && !FileManager.default.fileExists(atPath: Paths.audioFile(file).path), "")
        await leftAlone(desk, check)
    }
}
