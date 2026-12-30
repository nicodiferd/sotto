import Foundation

/// Made-up sequences of calls on a made-up clock: what is offered, what is
/// asked, and what ends by itself. No real call app is looked at.
@MainActor
enum CallTests {
    typealias Check = (String, Bool, String) -> Void

    static func run(_ model: AppModel, check: Check) async {
        going(check)
        await largeModel(model, check)
        await days(model, check)
    }

    // MARK: Which calls go on

    private static func going(_ check: Check) {
        let start = Date(timeIntervalSince1970: 0)
        /// Looks every two seconds, like the watcher.
        func look(_ watch: inout CallWatch, _ from: Int, _ to: Int, using: Set<String>, playing: Set<String> = [], recorded: Set<String> = []) -> [CallWatch.Event] {
            stride(from: from, to: to, by: 2).flatMap { watch.update(using: using, playing: playing, recorded: recorded, now: start + Double($0)) }
        }
        var watch = CallWatch()
        _ = look(&watch, 0, 10, using: ["Zoom"], playing: ["Zoom"])
        let muted = look(&watch, 10, 2_000, using: [], playing: ["Zoom"])
        check("an app that lets go of the microphone on mute has not ended the call", muted.isEmpty && watch.calls == ["Zoom"] && watch.isCalling, "\(muted)")
        check("and unmuting is not a new call", look(&watch, 2_000, 2_020, using: ["Zoom"], playing: ["Zoom"]).isEmpty, "")
        check("without microphone and sound it is over", look(&watch, 2_020, 2_040, using: []) == [.callEnded(app: "Zoom")] && !watch.isCalling, "\(watch.calls)")

        var browser = CallWatch()
        _ = look(&browser, 0, 20, using: ["Chrome"], playing: ["Chrome"])
        _ = look(&browser, 20, 60, using: [], playing: ["Chrome"])
        check("a browser may be muted too", browser.isCalling && browser.doubtful.isEmpty, "")
        _ = look(&browser, 60, 200, using: [], playing: ["Chrome"], recorded: ["Chrome"])
        check("but one that only plays for minutes may be a video", !browser.isCalling && browser.doubtful == ["Chrome"] && browser.calls == ["Chrome"], "")

        var typing = CallWatch()
        _ = look(&typing, 0, 60, using: ["Chrome"])
        check("voice typing in a browser is no call", !typing.isCalling, "")
        var fresh = CallWatch()
        _ = fresh.update(using: ["Teams"], now: start)
        check("a call app at the microphone counts at once", fresh.isCalling && fresh.calls.isEmpty, "")

        var asleep = CallWatch()
        _ = look(&asleep, 0, 10, using: ["Zoom"])
        _ = asleep.update(using: [], now: start + 10)
        asleep.slept(3_600)
        check("sleep does not end a call", asleep.update(using: [], now: start + 3_612).isEmpty && asleep.calls == ["Zoom"], "")
    }

    // MARK: The large notes model

    private static func largeModel(_ model: AppModel, _ check: Check) async {
        let watcher = MeetingWatcher(meetings: model.meetings, dictation: model.controller, settings: model.settings)
        let before = (model.meetings.isOnCall, model.settings.meetingPromptEnabled)
        defer { (model.meetings.isOnCall, model.settings.meetingPromptEnabled) = before }
        model.meetings.isOnCall = { watcher.isCalling }
        // The offers switched off: the memory is the call's all the same.
        model.settings.meetingPromptEnabled = false
        watcher.sound = { .init(recording: ["Zoom"], playing: ["Zoom"]) }
        watcher.tick(now: Date(timeIntervalSince1970: 0))
        check("a call that is not recorded keeps the larger notes model away", !model.meetings.isRecording && model.meetings.isCalling, "")
        let tuning = await model.meetings.notesModel.prepare(NotesModel.choices[0].id)
        let used = await model.meetings.notesModel.modelID
        check("so the notes are written with the everyday one", tuning.wordsPerPart == NotesWriter.Tuning.small.wordsPerPart && used != NotesModel.choices[0].id, "")
        await model.meetings.notesModel.done(after: 0)
        watcher.sound = { .init() }
        for second in stride(from: 2.0, to: 20, by: 2) { watcher.tick(now: Date(timeIntervalSince1970: second)) }
        check("after the call it may come", !model.meetings.isCalling, "")
    }

    // MARK: A day of calls

    /// A watcher with made-up calls, a made-up clock and recordings that record nothing.
    @MainActor
    private final class Day {
        let watcher: MeetingWatcher
        let meetings: MeetingController
        var time = 0.0
        var using = Set<String>(), playing = Set<String>()
        var isDictating = false
        /// Somebody speaks all the time, until this says when it was last.
        var spoken: Double?
        var isQuiet = false
        var begun: [String] = []
        var people: [String] = []
        var windows = 0
        var event: CalendarMeeting?
        /// Begins within a minute.
        var next: CalendarMeeting?

        static let zero = Date(timeIntervalSince1970: 100_000)
        var now: Date { Self.zero + time }

        init(_ model: AppModel) {
            meetings = model.meetings
            watcher = MeetingWatcher(meetings: model.meetings, dictation: model.controller, settings: model.settings)
            watcher.sound = { [unowned self] in .init(recording: using, playing: playing) }
            watcher.isDictating = { [unowned self] in isDictating }
            watcher.lastSpoken = { [unowned self] in isQuiet ? spoken.map { Self.zero + $0 } : now }
            watcher.showMeetings = { [unowned self] in windows += 1 }
            watcher.calendar = { [unowned self] _ in event }
            watcher.soonInCalendar = { [unowned self] _ in next }
            watcher.record = { [unowned self] title, people in
                begun.append(title)
                self.people = people
                meetings.startPretend()
                if let id = meetings.activeID, !title.isEmpty { meetings.setTitle(id, title) }
            }
        }

        /// Looks every two seconds, like the timer.
        func pass(_ seconds: Double) {
            let end = time + seconds
            while time < end {
                time += 2
                watcher.tick(now: now)
            }
        }
        func sleep(_ seconds: Double) { time += seconds }
        func call(_ apps: String...) { (using, playing) = (Set(apps), Set(apps)) }
        func mute() { using = [] }
        func hush() { if !isQuiet { (isQuiet, spoken) = (true, time) } }
        func talk() { isQuiet = false }
        var kind: MeetingWatcher.Offer.Kind? { watcher.offer?.kind }
        var isRecording: Bool { meetings.isRecording }

        /// A recording that began without the offer.
        func newMeeting() {
            meetings.startPretend()
            pass(2)
        }

        func end() async {
            meetings.stop()
            for _ in 0..<100 where meetings.isBusy { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
    }

    private static func days(_ model: AppModel, _ check: Check) async {
        let known = Set(model.store.meetings.map(\.id))
        let (offers, muted, sounds) = (model.settings.meetingPromptEnabled, model.settings.meetingPromptMutedApps, model.settings.playSounds)
        defer {
            (model.settings.meetingPromptEnabled, model.settings.meetingPromptMutedApps, model.settings.playSounds) = (offers, muted, sounds)
            for meeting in model.store.meetings where !known.contains(meeting.id) { model.store.deleteMeeting(meeting.id) }
        }
        model.settings.meetingPromptEnabled = true
        model.settings.playSounds = false
        model.settings.meetingPromptMutedApps = []
        for part in [dictating, backToBack, overlapping, endings, muting, rooms, sleeping, calendar, speaking, again, late, declining, first] { await part(model, check) }
    }

    private static func dictating(_ model: AppModel, _ check: Check) async {
        let day = Day(model)
        day.isDictating = true
        day.call("Zoom")
        day.pass(30)
        check("nothing comes up in the middle of a dictation", day.kind == nil, "")
        day.isDictating = false
        day.pass(2)
        check("a call that began during a dictation is offered right after it", day.kind == .call(app: "Zoom"), "\(String(describing: day.kind))")
        day.pass(1_200)
        check("the offer stays, as one line", day.kind == .call(app: "Zoom") && day.watcher.isFolded, "")
        day.watcher.unfold()
        check("a click shows all of it", !day.watcher.isFolded, "")
        day.watcher.dismiss()
        day.pass(600)
        check("Not Now is for the whole call", day.kind == nil, "")
        day.call()
        day.pass(20)
        day.call("Zoom")
        day.pass(10)
        check("and not for the next one", day.kind == .call(app: "Zoom"), "")
        day.call()
        day.pass(14)
        check("the offer goes with the call", day.kind == nil, "")

        day.isDictating = true
        day.call("Zoom")
        day.pass(20)
        day.call()
        day.pass(20)
        day.isDictating = false
        day.pass(10)
        check("a call that is over is not offered", day.kind == nil, "")
        day.call("Zoom")
        day.pass(10)
        day.watcher.mute()
        day.pass(10)
        check("Never is for every call of that app", day.kind == nil && model.settings.meetingPromptMutedApps == ["Zoom"], "")
        model.settings.meetingPromptMutedApps = []
    }

    private static func backToBack(_ model: AppModel, _ check: Check) async {
        let day = Day(model)
        day.call("Zoom")
        day.pass(10)
        day.watcher.accept()
        let first = day.meetings.activeID
        check("saying yes records", day.isRecording && day.kind == .started && day.windows == 0, "")
        day.pass(1_800)
        check("nothing is asked while the call goes on", day.kind == nil, "")
        day.call()
        day.pass(14)
        check("the end of the call is asked about", day.kind == .ended(app: "Zoom"), "")
        day.call("Teams")
        day.pass(10)
        check("the next call offers a new meeting", day.kind == .next(app: "Teams") && day.meetings.activeID == first, "\(String(describing: day.kind))")
        day.watcher.accept()
        check("one click ends this one and begins the next",
            day.isRecording && day.meetings.activeID != first && day.begun.count == 2 && model.store.meeting(first ?? "")?.status != .recording, "")
        day.pass(60)
        check("which has its own call", day.kind == nil, "")
        day.call()
        day.pass(14)
        check("and its own end", day.kind == .ended(app: "Teams"), "")
        day.watcher.accept()
        check("Stop Meeting stops", !day.isRecording, "")
        day.pass(10)
        check("and nothing more is asked", day.kind == nil, "")
        await day.end()
    }

    private static func overlapping(_ model: AppModel, _ check: Check) async {
        let day = Day(model)
        day.call("Zoom")
        day.pass(10)
        day.newMeeting()
        check("a call that is recorded some other way is not offered any more", day.kind == nil, "\(String(describing: day.kind))")
        day.call("Zoom", "Slack")
        day.pass(1_000)
        check("a second call beside the first is offered, and stays", day.kind == .next(app: "Slack"), "")
        await day.end()
        day.pass(2)
        check("once the recording is over, it is offered on its own", day.kind == .call(app: "Slack"), "\(String(describing: day.kind))")
        day.watcher.dismiss()
        day.pass(10)
        check("the first one is not offered again", day.kind == nil, "")

        day.newMeeting()
        day.call("Zoom", "Slack", "Teams")
        day.pass(10)
        day.watcher.dismiss()
        day.pass(60)
        check("Same Meeting takes the call in", day.kind == nil && day.isRecording, "")
        day.call("Teams")
        day.pass(20)
        check("then it ends with the last of its calls", day.kind == nil, "")
        day.call()
        day.pass(14)
        check("and not before", day.kind == .ended(app: "Teams"), "\(String(describing: day.kind))")
        await day.end()
    }

    private static func endings(_ model: AppModel, _ check: Check) async {
        let day = Day(model)
        // Begun by hand a little early.
        day.newMeeting()
        day.pass(120)
        day.call("Zoom")
        day.pass(600)
        check("a call that begins right after New Meeting belongs to it", day.kind == nil, "\(String(describing: day.kind))")
        if let id = day.meetings.activeID { day.meetings.setTitle(id, "Launch planning") }
        day.call()
        day.pass(14)
        check("its end is noticed although nobody took the offer", day.kind == .ended(app: "Zoom"), "")
        day.pass(600)
        check("while somebody speaks it goes on, and the question stays", day.isRecording && day.kind == .ended(app: "Zoom"), "")
        day.hush()
        day.pass(170)
        check("a short silence ends nothing", day.isRecording, "")
        day.isDictating = true
        day.pass(60)
        check("nor does it end during a dictation", day.isRecording, "")
        day.isDictating = false
        day.pass(4)
        var over = false
        if case .over = day.kind { over = true }
        check("nobody there and nobody speaking: the recording ends by itself and says so", !day.isRecording && over && day.watcher.offer?.title == "Launch planning", "\(String(describing: day.kind))")
        day.pass(600)
        day.watcher.accept()
        check("Go On records again", day.isRecording && day.begun.last == "Launch planning, continued", "\(day.begun)")
        day.talk()
        day.pass(20)
        day.call("Zoom")
        day.pass(20)
        day.call()
        day.pass(14)
        day.watcher.dismiss()
        day.hush()
        day.pass(500)
        check("after Keep Recording only a long silence counts", day.isRecording && day.kind == nil, "")
        await day.end()

        // From the end of a call to the end of the recording.
        let last = Day(model)
        last.call("Zoom")
        last.pass(10)
        last.newMeeting()
        last.pass(100)
        last.call()
        last.hush()
        let gone = last.time
        while last.isRecording, last.time < gone + 3_600 { last.pass(2) }
        check("a forgotten recording goes on for less than four minutes", last.time - gone < 240, "\(last.time - gone) s")
        print("a forgotten recording ended \(Int(last.time - gone)) s after the call")
        await last.end()
    }

    private static func muting(_ model: AppModel, _ check: Check) async {
        let day = Day(model)
        day.call("Zoom")
        day.pass(10)
        day.newMeeting()
        day.mute()
        day.hush()
        day.pass(560)
        check("a muted call in a call app is not asked about", day.kind == nil && day.isRecording, "\(String(describing: day.kind))")
        day.pass(7_200)
        check("and never ends by itself, also in a long silence", day.isRecording, "")
        await day.end()

        let web = Day(model)
        web.call("Chrome")
        web.pass(20)
        web.newMeeting()
        web.mute()
        web.pass(100)
        check("a browser that is muted for a moment is not asked about", web.kind == nil, "")
        web.pass(60)
        check("after minutes it may be over: then it asks", web.kind == .ended(app: "Chrome"), "")
        web.hush()
        web.pass(7_200)
        check("but ends nothing, whoever is silent", web.isRecording && web.kind == .ended(app: "Chrome"), "")
        web.call("Chrome")
        web.pass(4)
        check("the question goes when the microphone is back", web.kind == nil, "\(String(describing: web.kind))")
        web.mute()
        web.pass(130)
        web.watcher.dismiss()
        web.pass(1_000)
        check("Keep Recording is remembered for that call", web.kind == nil, "")
        web.call()
        web.pass(14)
        check("until it is really over", web.kind == .ended(app: "Chrome"), "")
        await web.end()
    }

    /// The owner joins first and waits: the call app plays exact silence.
    private static func first(_ model: AppModel, _ check: Check) async {
        let heard = SoundKeeper.hasHeardMac.withLock { $0 }
        defer { SoundKeeper.hasHeardMac.withLock { $0 = heard } }
        let silent = SoundState(trouble: .silent, isCall: true)
        for wasHeard in [true, false] {
            SoundKeeper.hasHeardMac.withLock { $0 = wasHeard }
            let day = Day(model)
            day.call("Zoom")
            day.pass(8)
            day.watcher.accept()
            // SoundKeeper says so after 20 seconds.
            day.pass(20)
            model.meetings.soundChanged(silent)
            var early = ""
            for _ in 0..<18 {
                day.pass(2)
                early += day.watcher.offer?.headline ?? ""
            }
            day.pass(8)
            let offer = day.watcher.offer
            let said = (offer?.headline ?? "nothing") + ". " + (offer?.detail ?? "")
            if wasHeard {
                check("somebody who waits alone in a call is left alone for a minute", early.isEmpty, early)
                check("then it is said plainly, without a permission that is there", said.hasPrefix("Nothing heard from the call yet") && !said.contains("system audio") && !said.contains("not fully"), said)
                day.watcher.dismiss()
                model.meetings.soundChanged(SoundState())
                day.pass(10)
                model.meetings.soundChanged(silent)
                day.pass(300)
                check("and only once in a meeting", day.watcher.offer == nil, day.watcher.offer?.headline ?? "")
            } else {
                check("when no sound of this Mac was ever heard the permission is named", said.hasPrefix("Nothing heard from the call yet") && said.contains("system audio") && !said.contains("not fully"), said)
            }
            model.meetings.soundChanged(SoundState())
            await day.end()
        }
    }

    private static func rooms(_ model: AppModel, _ check: Check) async {
        let day = Day(model)
        day.newMeeting()
        day.pass(3_600)
        check("a meeting in a room is never asked about a call", day.kind == nil && day.isRecording, "")
        day.hush()
        day.pass(590)
        check("a pause is a pause", day.kind == nil, "")
        day.pass(20)
        check("after a long silence it asks", day.kind == .silent, "")
        day.talk()
        day.pass(2)
        check("somebody speaks: the question goes", day.kind == nil && day.isRecording, "")
        day.hush()
        day.pass(1_190)
        check("the recording is still there after a long break", day.isRecording && day.kind == .silent, "")
        day.pass(20)
        check("and ends when nobody comes back", !day.isRecording, "")
        day.pass(10)
        day.watcher.dismiss()
        day.pass(4)
        check("OK is the end of it", day.kind == nil, "")
        await day.end()

        // The headset was switched and the sound of the call does not come back: that is no silence.
        day.talk()
        day.newMeeting()
        day.pass(60)
        model.meetings.soundChanged(SoundState(trouble: .stopped(since: Date()), isCall: true))
        day.hush()
        day.pass(3_600)
        check("a recording does not end while the sound of the call is missing", day.isRecording && day.kind != .silent, "\(String(describing: day.kind))")
        model.meetings.soundChanged(SoundState())
        day.pass(1_260)
        check("once it is back a long silence counts again", !day.isRecording, "")
        await day.end()

        day.talk()
        day.newMeeting()
        day.pass(1_200)
        day.call("Zoom")
        day.pass(10)
        check("a call long after a meeting in a room began is a new one", day.kind == .next(app: "Zoom"), "")
        model.settings.meetingPromptEnabled = false
        day.pass(4)
        check("with the offers switched off it is not offered", day.kind == nil, "")
        model.settings.meetingPromptEnabled = true
        await day.end()
    }

    private static func sleeping(_ model: AppModel, _ check: Check) async {
        let day = Day(model)
        day.call("Zoom")
        day.pass(10)
        day.newMeeting()
        day.pass(100)
        day.hush()
        day.sleep(28_800)
        day.pass(8)
        check("a night's sleep does not end a call that is still there", day.isRecording && day.kind == nil, "\(String(describing: day.kind))")
        day.call()
        day.pass(6)
        day.sleep(3_600)
        day.pass(4)
        check("sleep does not count as the end of a call", day.kind == nil, "\(String(describing: day.kind))")
        day.pass(10)
        check("the time after it does", day.kind == .ended(app: "Zoom"), "")
        day.sleep(3_600)
        day.pass(60)
        check("nor does it count as time to answer", day.isRecording, "")
        day.pass(180)
        check("then it ends as usual", !day.isRecording, "")
        await day.end()
    }

    private static func calendar(_ model: AppModel, _ check: Check) async {
        let day = Day(model)
        func event(_ title: String) -> CalendarMeeting {
            CalendarMeeting(id: title, title: title, people: ["Ana Lopez", "Ben"], start: day.now, hasCallLink: true)
        }
        day.event = event("Weekly sync")
        day.pass(2)
        day.watcher.newMeeting()
        check("New Meeting in the menu bar takes the title and the people from the calendar", day.begun == ["Weekly sync"] && day.people == ["Ana Lopez", "Ben"], "\(day.begun) \(day.people)")
        check("and leaves the call in front", day.windows == 0 && day.kind == .started, "")
        day.call("Zoom")
        day.pass(60)
        day.call()
        day.pass(30)
        day.call("Zoom")
        day.pass(10)
        check("somebody who drops out and joins again is in the same meeting", day.kind == nil, "\(String(describing: day.kind))")
        day.call()
        day.pass(30)
        day.event = event("Budget")
        day.call("Zoom")
        day.pass(10)
        check("the next meeting of the calendar is offered by its name", day.kind == .next(app: "Zoom") && day.watcher.offer?.headline == "Budget", "\(String(describing: day.watcher.offer))")
        day.event = nil
        day.watcher.accept()
        check("with what the calendar said when it began", day.begun.last == "Budget" && day.people == ["Ana Lopez", "Ben"], "\(day.begun)")
        MenuWords.meeting(day.meetings, day.watcher)
        check("Stop Meeting in the menu bar shows what became of it", !day.isRecording && day.windows == 1, "")
        await day.end()
    }

    // MARK: Found in the review of 4.2

    private static func again(_ model: AppModel, _ check: Check) async {
        // Music in another tab hides the end of a call in a browser.
        let web = Day(model)
        web.call("Chrome")
        web.pass(20)
        web.newMeeting()
        web.mute()
        web.pass(4)
        await web.end()
        web.pass(600)
        web.call("Chrome")
        web.pass(12)
        check("the next call in a browser that kept playing is offered", web.kind == .call(app: "Chrome"), "\(String(describing: web.kind))")
        let close = Day(model)
        close.call("Chrome")
        close.pass(20)
        close.newMeeting()
        close.mute()
        close.pass(4)
        await close.end()
        close.pass(56)
        close.call("Chrome")
        close.pass(12)
        check("also when it begins a minute after the last one", close.kind == .call(app: "Chrome"), "\(String(describing: close.kind))")

        // Not Now, in a browser that lets go of the microphone on mute.
        let no = Day(model)
        no.call("Chrome")
        no.pass(20)
        no.watcher.dismiss()
        var asked = 0
        for _ in 0..<5 {
            no.mute()
            no.pass(30)
            no.call("Chrome")
            for _ in 0..<15 {
                no.pass(2)
                if no.kind != nil { asked += 1 }
            }
        }
        check("after Not Now nobody is asked again at every unmuting", asked == 0, "\(asked)")
        no.mute()
        no.pass(130)
        no.call("Chrome")
        no.pass(12)
        check("two minutes later it is the next call", no.kind == .call(app: "Chrome"), "\(String(describing: no.kind))")

        let idle = Day(model)
        idle.call("Chrome")
        idle.pass(20)
        idle.mute()
        idle.pass(130)
        check("and an unanswered offer does not outlive its call", idle.kind == nil, "\(String(describing: idle.kind))")

        let quick = Day(model)
        quick.call("Zoom")
        quick.pass(10)
        quick.newMeeting()
        quick.pass(600)
        quick.call()
        quick.pass(6)
        quick.call("Zoom")
        quick.pass(10)
        check("the next call in the same app is offered after a few seconds", quick.kind == .next(app: "Zoom"), "\(String(describing: quick.kind))")
        quick.watcher.dismiss()
        quick.call()
        quick.pass(2)
        quick.call("Zoom")
        quick.pass(20)
        check("a hiccup is not a new call", quick.kind == nil, "\(String(describing: quick.kind))")

        // Muted, silent for a moment, and the others go on.
        quick.mute()
        quick.playing = []
        quick.hush()
        quick.pass(14)
        quick.playing = ["Zoom"]
        quick.pass(600)
        quick.playing = []
        quick.pass(20)
        check("a recording does not end while its call app plays", quick.isRecording, "")
        quick.pass(200)
        check("but minutes after that", !quick.isRecording, "")
        await quick.end()
    }

    private static func late(_ model: AppModel, _ check: Check) async {
        let day = Day(model)
        day.call("Zoom")
        day.pass(20)
        day.call()
        day.pass(4)
        day.newMeeting()
        day.hush()
        day.pass(300)
        check("a meeting in a room right after a call is not asked about that call", day.isRecording && day.kind == nil, "\(String(describing: day.kind))")
        await day.end()

        day.talk()
        day.call("Zoom")
        day.pass(20)
        day.call()
        day.pass(4)
        day.newMeeting()
        day.call("Teams")
        day.pass(20)
        check("the call that was meant belongs to it", day.kind == nil, "\(String(describing: day.kind))")
        day.call()
        day.pass(14)
        check("and so does its end", day.kind == .ended(app: "Teams"), "")
        await day.end()

        day.pass(20)
        day.call("Zoom")
        day.pass(10)
        day.call()
        day.newMeeting()
        day.call("Zoom")
        day.pass(20)
        day.call()
        day.pass(14)
        check("a call that was only quiet for a moment when the recording began is its call", day.kind == .ended(app: "Zoom"), "\(String(describing: day.kind))")
        await day.end()

        let host = Day(model)
        host.event = CalendarMeeting(id: "Weekly sync", title: "Weekly sync", people: [], start: host.now, hasCallLink: true)
        host.pass(2)
        host.watcher.newMeeting()
        host.pass(420)
        host.call("Zoom")
        host.pass(10)
        check("a call that begins late in the same calendar meeting belongs to it", host.kind == nil, "\(String(describing: host.kind))")
        host.call()
        host.pass(14)
        check("and its end is noticed", host.kind == .ended(app: "Zoom"), "")
        await host.end()
    }

    private static func declining(_ model: AppModel, _ check: Check) async {
        let day = Day(model)
        let budget = CalendarMeeting(id: "Budget", title: "Budget review", people: [], start: day.now + 60, hasCallLink: true)
        day.next = budget
        day.pass(2)
        check("a calendar meeting is offered before it begins", day.kind == .upcoming, "\(String(describing: day.kind))")
        day.watcher.dismiss()
        (day.next, day.event) = (nil, budget)
        day.call("Zoom")
        day.pass(20)
        check("Not Now before the call is not asked again when it begins", day.kind == nil, "\(String(describing: day.kind))")
        day.call()
        day.pass(1_200)
        day.call("Slack")
        day.pass(20)
        check("another call later in the same calendar meeting is offered", day.kind == .call(app: "Slack"), "\(String(describing: day.kind))")
        day.call()
        day.pass(20)
        day.event = CalendarMeeting(id: "Launch", title: "Launch", people: [], start: day.now, hasCallLink: true)
        day.call("Zoom")
        day.pass(20)
        check("the call after that is offered", day.kind == .call(app: "Zoom"), "\(String(describing: day.kind))")
        check("one line is still a question", day.watcher.offer?.line == "Record Launch?", day.watcher.offer?.line ?? "")
        check("also for the next call", MeetingWatcher.Offer(kind: .next(app: "Zoom"), title: "Launch", people: []).line == "New call: Launch", "")

        let panel = AsidePanel.make(AsideView(title: "Made up", text: "Made up.", buttons: ["OK"]))
        check("the question at Quit comes over a call that fills the screen", panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]), "")
    }

    // MARK: What counts as speaking, and quitting

    private static func speaking(_ model: AppModel, _ check: Check) async {
        let meetings = model.meetings, store = model.store
        meetings.startPretend()
        guard let id = meetings.activeID, let started = meetings.started else { return check("a pretend meeting runs", false, "") }
        func line(_ end: Double, _ track: MeetingSegment.Track) -> String {
            let line = MeetingSegment(id: UUID().uuidString, meetingID: id, track: track, speaker: MeetingSegment.me, start: end - 5, end: end, text: "Made up.")
            store.addSegment(line)
            return line.id
        }
        _ = line(1_000, .system)
        let own = line(2_000, .mic)
        func last() -> Double { meetings.lastSpoken()?.timeIntervalSince(started) ?? -1 }
        check("the last line says when somebody last spoke", abs(last() - 2_000) < 0.01, "\(last())")
        store.updateMeeting(id) { $0.details.dictated = [own] }
        check("a dictation into another app is not part of the meeting", abs(last() - 1_000) < 0.01, "\(last())")
        store.updateMeeting(id) { $0.details.missed = [.init(track: 1, start: 2_990, end: 3_000)] }
        check("speech that could not be read counts", abs(last() - 3_000) < 0.01, "\(last())")
        store.updateMeeting(id) { $0.details.missed = nil }
        meetings.stop()
        for _ in 0..<100 where meetings.isBusy { try? await Task.sleep(nanoseconds: 50_000_000) }
        store.deleteMeeting(id)

        check("Quit asks during a recorded meeting", QuitQuestion.about(isRecording: true, hasUnkept: false, isFree: false) == .meeting, "")
        check("and about captions as before", QuitQuestion.about(isRecording: false, hasUnkept: true, isFree: false) == .captions, "")
        check("not without either", QuitQuestion.about(isRecording: false, hasUnkept: false, isFree: false) == nil, "")
        check("logging out and shutting down are not held up", QuitQuestion.about(isRecording: true, hasUnkept: true, isFree: true) == nil, "")
        check("Return goes on with the meeting", QuitQuestion.words.buttons.first == "Go On", "")
    }
}
