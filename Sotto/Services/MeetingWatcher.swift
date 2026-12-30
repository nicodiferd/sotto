import AppKit
import Combine
import CoreAudio
import EventKit
import Foundation

/// The apps a call happens in. A browser counts, because Meet and other web
/// calls run inside one.
enum CallApps {
    static let known: [(prefix: String, name: String)] = [
        ("us.zoom.xos", "Zoom"),
        ("com.microsoft.teams", "Teams"),
        ("com.hnc.Discord", "Discord"),
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.apple.FaceTime", "FaceTime"),
        ("com.cisco.webexmeetingsapp", "Webex"),
        ("Cisco-Systems.Spark", "Webex"),
        ("net.whatsapp.WhatsApp", "WhatsApp"),
        ("com.apple.avconferenced", "FaceTime"),
        ("com.webex.meetingmanager", "Webex"),
        ("org.whispersystems.signal-desktop", "Signal"),
        ("ru.keepcoder.Telegram", "Telegram"),
        ("com.logmein.GoToMeeting", "GoTo"),
        ("com.logmein.goto", "GoTo"),
        ("com.ringcentral.glip", "RingCentral"),
        ("com.google.Chrome", "Chrome"),
        ("com.apple.Safari", "Safari"),
        ("com.apple.WebKit", "Safari"),
        ("company.thebrowser.Browser", "Arc"),
        ("com.microsoft.edgemac", "Edge"),
        ("org.mozilla.firefox", "Firefox"),
        ("com.brave.Browser", "Brave"),
        ("company.thebrowser.dia", "Dia"),
        ("org.chromium.Chromium", "Chromium"),
        ("com.vivaldi.Vivaldi", "Vivaldi"),
        ("com.operasoftware.Opera", "Opera"),
        ("app.zen-browser.zen", "Zen"),
        ("ai.perplexity.comet", "Comet"),
        ("com.openai.atlas", "Atlas"),
    ]

    /// In these, an open microphone can also be voice typing or a recorder.
    static let browsers: Set<String> = [
        "Chrome", "Safari", "Arc", "Edge", "Firefox", "Brave", "Dia", "Chromium", "Vivaldi", "Opera", "Zen", "Comet",
        "Atlas",
    ]

    /// What call apps are doing with sound right now.
    struct Activity: Equatable {
        var recording = Set<String>()
        var playing = Set<String>()
    }

    /// The call app a bundle id belongs to. Helper processes ("...Chrome.helper") count as their app.
    static func name(for bundleID: String) -> String? {
        known.first { bundleID.hasPrefix($0.prefix) }?.name
    }

    /// Call apps that have the microphone open right now.
    static func usingMicrophone() -> Set<String> { activity().recording }

    /// Which call apps are recording and which are playing. Read-only: this
    /// asks Core Audio about processes, never for their sound.
    static func activity() -> Activity {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return Activity() }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return Activity() }

        func isRunning(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var runningAddress = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            return AudioObjectGetPropertyData(object, &runningAddress, 0, nil, &runningSize, &running) == noErr && running != 0
        }
        var found = Activity()
        for object in objects {
            let recording = isRunning(object, kAudioProcessPropertyIsRunningInput)
            let playing = isRunning(object, kAudioProcessPropertyIsRunningOutput)
            guard recording || playing else { continue }
            var bundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var bundleAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(object, &bundleAddress, 0, nil, &bundleSize, &bundle) == noErr,
                let id = bundle?.takeRetainedValue() as String?, let app = name(for: id)
            else { continue }
            if recording { found.recording.insert(app) }
            if playing { found.playing.insert(app) }
        }
        return found
    }
}

/// Which calls are going on, from what call apps do with the microphone and the
/// speakers. Pure state, so the rules can be tested without a call.
struct CallWatch {
    enum Event: Equatable {
        /// A call has been going for a few seconds: offer to record it.
        case callStarted(app: String)
        /// The app let go of the microphone and of the speakers.
        case callEnded(app: String)
    }

    /// An app has to hold the microphone this long before it counts as a call.
    static let settle: TimeInterval = 4
    /// A browser has to hold it longer, and play sound too: voice typing and
    /// voice search only listen, a call does both.
    static let browserSettle: TimeInterval = 8
    /// Some apps let go of the microphone on mute, and go on playing the others.
    /// A call is over when an app has done neither for this long.
    static let gone: TimeInterval = 10
    /// One that was silent this long and takes the microphone again is in the next call.
    static let between: TimeInterval = 4
    /// A browser may also play a video after the call, so without the
    /// microphone it only counts as a call for this long.
    static let doubt: TimeInterval = 120

    private struct Call {
        var app: String
        /// Since when the app does without the microphone, and since when it is quiet as well.
        var away: Date?
        var silent: Date?
    }

    private var since: [String: Date] = [:]
    private var known: [Call] = []
    private var now = Date.distantPast

    /// Calls that go on, also muted ones, in the order they began.
    var calls: [String] { known.map(\.app) }

    /// True while a call app holds the microphone, and while a call is only muted.
    var isCalling: Bool {
        since.keys.contains { !CallApps.browsers.contains($0) } || known.contains { !isDoubtful($0) }
    }

    /// Calls somebody is in right now: not one that was just hung up.
    var active: Set<String> { Set(known.filter { $0.silent == nil && !isDoubtful($0) }.map(\.app)) }

    /// Calls that may be over: a browser that went on playing without the microphone.
    var doubtful: Set<String> { Set(known.filter(isDoubtful).map(\.app)) }

    private func isDoubtful(_ call: Call) -> Bool {
        guard let away = call.away, CallApps.browsers.contains(call.app) else { return false }
        return now.timeIntervalSince(away) >= Self.doubt
    }

    /// The Mac was asleep: that time says nothing about a call.
    mutating func slept(_ seconds: TimeInterval) {
        for app in since.keys { since[app]? += seconds }
        for index in known.indices {
            known[index].away? += seconds
            known[index].silent? += seconds
        }
    }

    /// `recorded` are the calls a recording belongs to. A doubtful one of those stays, so that
    /// unmuting does not ask to end the meeting. Any other makes room for the next call.
    /// `refused` are calls the owner said no to: a short mute in one of them is not the next call.
    mutating func update(
        using apps: Set<String>, playing: Set<String> = [], recorded: Set<String> = [], refused: Set<String> = [], now: Date
    ) -> [Event] {
        self.now = now
        var events: [Event] = []
        for app in apps where since[app] == nil { since[app] = now }
        for app in Array(since.keys) where !apps.contains(app) { since[app] = nil }
        for index in known.indices {
            let app = known[index].app
            let isHeld = apps.contains(app)
            if isHeld, let silent = known[index].silent, now.timeIntervalSince(silent) >= Self.between {
                events.append(.callEnded(app: app))
            } else if isHeld, !recorded.contains(app), !refused.contains(app), CallApps.browsers.contains(app), let away = known[index].away,
                now.timeIntervalSince(away) >= Self.gone
            {
                // Another tab may have played all the time between two calls.
                events.append(.callEnded(app: app))
            }
            known[index].away = isHeld ? nil : known[index].away ?? now
            known[index].silent = isHeld || playing.contains(app) ? nil : known[index].silent ?? now
        }
        for call in known {
            let isGone = call.silent.map { now.timeIntervalSince($0) >= Self.gone } ?? false
            if isGone || (isDoubtful(call) && !recorded.contains(call.app)) { events.append(.callEnded(app: call.app)) }
        }
        known.removeAll { events.contains(.callEnded(app: $0.app)) }
        for (app, start) in since.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) where !calls.contains(app) {
            let browser = CallApps.browsers.contains(app)
            guard now.timeIntervalSince(start) >= (browser ? Self.browserSettle : Self.settle),
                !browser || playing.contains(app)
            else { continue }
            known.append(Call(app: app))
            events.append(.callStarted(app: app))
        }
        return events
    }
}

/// What the calendar says about the meeting happening now or about to start.
struct CalendarMeeting: Equatable {
    var id: String
    var title: String
    var people: [String]
    var start: Date
    var hasCallLink: Bool
    /// What the invitation says, without links and dial-in details.
    var agenda = ""
    /// The same for every time a repeating meeting takes place. Nil for a single one.
    var series: String?

    /// At most 150 words of what a person wrote into the invitation.
    static func agenda(from notes: String?) -> String {
        guard var text = notes, !text.isEmpty else { return "" }
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let dialIn = #"(?i)https?://|www\.|\b(meeting id|passcode|password|pin|dial|one tap|join (by|with|the|zoom|on|from)|find your local|phone conference|conference id|video system|sip:|tel:)\b|^[\s\-_=*~.]{4,}$|^[+\d\s(),#\-]{7,}$|\S+@\S+"#
        let rows = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.range(of: dialIn, options: .regularExpression) == nil }
        return rows.joined(separator: "\n").split(separator: " ", omittingEmptySubsequences: true).prefix(150).joined(separator: " ")
    }

    private static let linkHosts = [
        "zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "discord.gg",
        "discord.com", "whereby.com", "facetime.apple.com", "slack.com/huddle",
    ]

    static func hasCallLink(in text: String) -> Bool {
        let lowered = text.lowercased()
        return linkHosts.contains { lowered.contains($0) }
    }

    /// "Ana Lopez" from a calendar attendee. An attendee with only an email
    /// address is left out: an address is not a name to label a voice with.
    static func personName(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, !name.contains("@")
        else { return nil }
        return name
    }
}

/// Watches for calls and calendar meetings, offers to record them, and follows
/// the call that is recorded. It never starts a recording on its own. It ends
/// one only when the call is over, nobody speaks and nobody answers.
@MainActor
final class MeetingWatcher: ObservableObject {
    struct Offer: Equatable {
        enum Kind: Equatable {
            case call(app: String)
            case upcoming
            /// Another call began while a meeting is recorded.
            case next(app: String)
            case ended(app: String)
            /// No call to go by, and nobody has spoken for a long time.
            case silent
            /// The recording ended by itself. The last word was at this time.
            case over(Date)
            /// Recording began without a window. Says so, and how to see it.
            case started
            /// Something is wrong with a recording that has no window to say it in.
            case trouble(String)
            /// Only silence came from the call so far. Whether macOS may not let Sotto listen.
            case quietCall(mayNeedPermission: Bool)
        }
        var kind: Kind
        var title: String
        var people: [String]

        var headline: String {
            switch kind {
            case .call(let app): return title.isEmpty ? "Call in \(app)" : title
            case .upcoming: return title
            case .next(let app): return title.isEmpty ? "New call in \(app)" : title
            case .ended: return "Call ended?"
            case .silent: return "Meeting over?"
            case .over: return title.isEmpty ? "Meeting ended" : "\(title) ended"
            case .started: return title.isEmpty ? "Recording" : "Recording \(title)"
            case .trouble: return "Meeting not fully recorded"
            case .quietCall: return MeetingController.nothingYet
            }
        }

        /// Once it is one line: still a question, and not only a title.
        var line: String {
            switch kind {
            case .call where !title.isEmpty: return "Record \(title)?"
            case .next where !title.isEmpty: return "New call: \(title)"
            default: return headline
            }
        }

        var detail: String {
            switch kind {
            case .call(let app):
                if !people.isEmpty { return "With \(people.prefix(3).joined(separator: ", ")). Record it?" }
                return title.isEmpty ? "Record it?" : "In \(app). Record it?"
            case .upcoming:
                return people.isEmpty
                    ? "Starts in a minute. Record it?"
                    : "Starts in a minute, with \(people.prefix(3).joined(separator: ", ")). Record it?"
            case .next: return "End this meeting and record the new call?"
            case .ended: return "Stop and write the notes?"
            case .silent: return "Nobody has spoken for a while. Stop it?"
            case .over(let last):
                return "Nobody spoke after \(last.formatted(date: .omitted, time: .shortened)). Go On records again."
            case .started: return "Stop it from the menu bar."
            case .trouble(let problem): return problem
            case .quietCall(let mayNeedPermission):
                return mayNeedPermission ? "If somebody is talking, let Sotto record system audio." : "Fine while you wait for the others."
            }
        }

        /// The buttons: the quiet one, and the one that does something.
        var answers: (no: String, yes: String) {
            switch kind {
            case .call, .upcoming: return ("Not Now", "Record")
            case .next: return ("Same Meeting", "New Meeting")
            case .ended, .silent: return ("Keep Recording", "Stop Meeting")
            case .over: return ("OK", "Go On")
            case .started, .trouble, .quietCall: return ("OK", "Open")
            }
        }
    }

    /// The recording that runs, as far as calls are concerned.
    private struct Following {
        var id: String
        var began: Date
        /// The calls that belong to it and go on.
        var calls: Set<String>
        var hadCall: Bool
        /// Calls that were just hung up when it began. One that is only quiet for a moment belongs to it.
        var leaving = Set<String>()
        /// The calendar meeting it began in.
        var event: String?
        /// The last of its calls ended, and nobody answered yet.
        var ended: (app: String, at: Date)?
        /// Calls the owner said go on although they look over.
        var kept = Set<String>()
        /// Silence is counted from here on.
        var quietFrom: Date
    }

    /// How long nobody may speak once the call is gone, before the recording ends by itself.
    static let patience: TimeInterval = 180
    /// Without a call only a long silence counts: when to ask, and when to end.
    static let longSilence: TimeInterval = 600, longestSilence: TimeInterval = 1_200
    /// A question is out of the way after this long, and stays small until it is answered.
    static let folds: TimeInterval = 45
    /// New Meeting is often clicked a little before the call begins.
    static let early: TimeInterval = 300
    /// A call that comes back this soon in the same calendar meeting is the same one.
    static let rejoin: TimeInterval = 120

    @Published private(set) var offer: Offer?
    /// The question was not answered for a while and only shows as one line.
    @Published private(set) var isFolded = false

    private let meetings: MeetingController
    private let settings: AppSettings
    private lazy var events = EKEventStore()
    private var watch = CallWatch()

    /// The world around it. The self test has its own.
    var sound: () -> CallApps.Activity = { CallApps.activity() }
    var isDictating: () -> Bool
    var lastSpoken: () -> Date?
    var record: (_ title: String, _ people: [String]) -> Void
    var showMeetings: () -> Void = { DashboardWindow.shared.show(.meetings) }
    var calendar: ((Date) -> CalendarMeeting?)?
    var soonInCalendar: ((Date) -> CalendarMeeting?)?

    private var lastTick: Date?
    private var timer: Timer?
    private var following: Following?
    /// Calls that need no offer any more: answered, or recorded.
    private var answered = Set<String>()
    /// Those among them that were answered with Not Now.
    private var refused = Set<String>()
    /// What the calendar said when a call began.
    private var invitations: [String: CalendarMeeting] = [:]
    private var soon: CalendarMeeting?
    private var offeredEvents = Set<String>()
    /// Calendar meetings that were answered with Not Now before their call began.
    private var declined = Set<String>()
    /// Something to know for a moment. It goes away on its own, and the question under it comes back.
    private var news: (offer: Offer, until: Date)?
    /// The question that is open, and since when it was seen.
    private var asked: (offer: Offer, at: Date, unfolded: Date)?
    /// The meeting that ended by itself, to go on with.
    private var over: (offer: Offer, invitation: CalendarMeeting?, at: Date)?
    /// The meeting was started without the window, and the call stayed in front.
    private var isQuiet = false
    private var troubled = Set<String>()
    /// Since when only silence comes from the call.
    private var silentFrom: Date?
    /// Who joins first waits a while. `SoundKeeper` has waited 20 seconds already: a minute in all.
    static let waitsAlone: TimeInterval = 40
    /// What the calendar said about a recording that was begun from here.
    private var invitation: (id: String, known: CalendarMeeting)?

    init(meetings: MeetingController, dictation: DictationController, settings: AppSettings) {
        self.meetings = meetings
        self.settings = settings
        isDictating = { [weak dictation] in dictation?.isRecording ?? false }
        lastSpoken = { [weak meetings] in meetings?.lastSpoken() }
        record = { [weak meetings] in meetings?.start(title: $0, people: $1.joined(separator: ", "), fromCalendar: true) }
    }

    func start() {
        guard !Practice.isOn else { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // Also while a menu is open: a call may end in it.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Whether a call goes on, also one that Sotto does not record.
    var isCalling: Bool { watch.isCalling }

    func tick(now: Date = Date()) {
        // Ticks stop while the Mac sleeps.
        if let last = lastTick, now.timeIntervalSince(last) > 20 { slept(now.timeIntervalSince(last), now: now) }
        lastTick = now
        let sound = sound()
        let wasCalling = watch.isCalling
        let events = watch.update(using: sound.recording, playing: sound.playing, recorded: following?.calls ?? [], refused: refused, now: now)
        // Also with the offers switched off: a large model leaves the memory to the call.
        if watch.isCalling, !wasCalling { Task { [meetings] in await meetings.notesModel.callBegan() } }
        follow(events, now: now)
        // Muted, and quiet for a moment: the call goes on after all. A browser may play anything.
        if let app = following?.ended?.app, sound.playing.contains(app), !CallApps.browsers.contains(app) { following?.quietFrom = now }
        // While the sound of the call is missing nobody knows whether somebody speaks.
        if meetings.captureProblem != nil, following?.ended == nil { following?.quietFrom = now }
        watchQuietMeeting(now: now)
        if endsByItself(now: now) { endByItself(now: now) }
        look(now: now)
    }

    private func slept(_ seconds: TimeInterval, now: Date) {
        watch.slept(seconds)
        following?.ended?.at += seconds
        following?.quietFrom = now
        asked?.at += seconds
    }

    // MARK: The recording and its call

    private func follow(_ events: [CallWatch.Event], now: Date) {
        if meetings.activeID != following?.id {
            // Whatever goes on when a recording begins belongs to it, however it was started.
            following = meetings.activeID.map {
                Following(
                    id: $0, began: now, calls: watch.active, hadCall: !watch.active.isEmpty, leaving: Set(watch.calls).subtracting(watch.active), event: currentCalendarMeeting(now: now)?.id,
                    quietFrom: now)
            }
            if following != nil {
                answered.formUnion(watch.calls)
                refused.subtract(watch.calls)
                over = nil
            }
        }
        for event in events {
            switch event {
            case .callStarted(let app):
                invitations[app] = currentCalendarMeeting(now: now)
                // Not Now is for the call of that meeting, not for every other one while it is in the calendar.
                if following == nil, let event = invitations[app], now.timeIntervalSince(event.start) < Self.early, declined.contains(event.id) {
                    answered.insert(app)
                    refused.insert(app)
                }
                guard let mine = following, !mine.calls.contains(app) else { continue }
                // The host may let people in late.
                let isSame = mine.event != nil && mine.event == invitations[app]?.id
                let isFirst = !mine.hadCall && (now.timeIntervalSince(mine.began) < Self.early || isSame)
                let isBack = isSame && mine.ended.map { now.timeIntervalSince($0.at) < Self.rejoin } == true
                if isFirst || isBack { belongs(app) }
            case .callEnded(let app):
                answered.remove(app)
                refused.remove(app)
                invitations[app] = nil
                following?.kept.remove(app)
                following?.leaving.remove(app)
                if following?.calls.remove(app) != nil, following?.calls.isEmpty == true { following?.ended = (app, now) }
            }
        }
        for app in following?.leaving.intersection(watch.active) ?? [] {
            following?.leaving.remove(app)
            belongs(app)
        }
    }

    /// The recording is of this call.
    private func belongs(_ app: String) {
        answered.insert(app)
        refused.remove(app)
        following?.calls.insert(app)
        following?.hadCall = true
        following?.ended = nil
    }

    private func silence(_ mine: Following, now: Date) -> TimeInterval {
        now.timeIntervalSince(max(lastSpoken() ?? .distantPast, mine.quietFrom))
    }

    /// What there is to ask right now. Worked out anew every time, so nothing
    /// is lost while a dictation or another recording is in the way.
    private func question(now: Date) -> Offer? {
        let newcomer = !settings.meetingPromptEnabled ? nil : watch.calls.last { !answered.contains($0) && !settings.meetingPromptMutedApps.contains($0) }
        if let app = newcomer {
            let known = invitations[app]
            return Offer(kind: following == nil ? .call(app: app) : .next(app: app), title: known?.title ?? "", people: known?.people ?? [])
        }
        guard let mine = following else { return over?.offer }
        if let ended = mine.ended { return Offer(kind: .ended(app: ended.app), title: "", people: []) }
        // A browser that plays without the microphone: muted, or a video after the call.
        if let app = mine.calls.sorted().first, mine.calls.isSubset(of: watch.doubtful), !mine.calls.isSubset(of: mine.kept) {
            return Offer(kind: .ended(app: app), title: "", people: [])
        }
        if watch.calls.isEmpty, !meetings.isMicrophoneDown, silence(mine, now: now) >= Self.longSilence {
            return Offer(kind: .silent, title: "", people: [])
        }
        return nil
    }

    /// Only when no call goes on, not even a muted one, when nobody speaks or
    /// dictates, and when the question was there to be answered.
    private func endsByItself(now: Date) -> Bool {
        guard let mine = following, watch.calls.isEmpty, !meetings.isMicrophoneDown, !isDictating(), let asked else { return false }
        let waited = now.timeIntervalSince(asked.at), silence = silence(mine, now: now)
        switch asked.offer.kind {
        case .ended: return mine.ended != nil && waited >= Self.patience && silence >= Self.patience
        case .silent: return waited >= Self.patience && silence >= Self.longestSilence
        default: return false
        }
    }

    private func endByItself(now: Date) {
        guard let mine = following else { return }
        let details = meetings.store.meeting(mine.id)?.details
        let last = max(lastSpoken() ?? .distantPast, mine.began)
        over = (
            Offer(kind: .over(last), title: details?.autoTitle == false ? details?.title ?? "" : "", people: details?.people ?? []),
            invitation?.id == mine.id ? invitation?.known : nil, now)
        meetings.stop()
        following = nil
    }

    // MARK: What is shown

    private func look(now: Date) {
        if let at = over?.at, now.timeIntervalSince(at) > 3_600 { over = nil }
        let question = question(now: now)
        if let current = news {
            var isPast = current.until <= now
            // The call the calendar announced is there, or it is recorded already.
            if current.offer.kind == .upcoming, following != nil || (question != nil && question != over?.offer) { isPast = true }
            if isPast { news = nil }
        }
        if news == nil, following == nil, question == nil || question == over?.offer, settings.meetingPromptEnabled,
            let next = upcomingCalendarMeeting(now: now)
        {
            offeredEvents.insert(next.id)
            soon = next
            news = (Offer(kind: .upcoming, title: next.title, people: next.people), now + 45)
        }
        if question != asked?.offer {
            // Nothing new comes up in the middle of a dictation.
            asked = question.flatMap { isDictating() ? nil : ($0, now, now) }
        }
        let shown = news?.offer ?? asked?.offer
        let folds = news == nil && asked.map { now.timeIntervalSince($0.unfolded) >= Self.folds } == true
        if isFolded != folds { isFolded = folds }
        if offer != shown { offer = shown }
    }

    private func tell(_ value: Offer, seconds: TimeInterval) {
        let now = lastTick ?? Date()
        news = (value, now + seconds)
        look(now: now)
    }

    /// The line was clicked: the whole question again.
    func unfold() {
        asked?.unfolded = lastTick ?? Date()
        isFolded = false
    }

    /// Shows an offer without a call (self-test screenshots).
    func preview(_ value: Offer?, folded: Bool = false) { (offer, isFolded) = (value, folded) }

    // MARK: Answers

    func accept() {
        guard let current = offer else { return }
        close(current)
        switch current.kind {
        case .ended, .silent: meetings.stop()
        case .call(let app):
            answered.insert(app)
            begin(invitations[app])
        case .next(let app):
            answered.insert(app)
            meetings.stop()
            begin(invitations[app])
        case .upcoming: begin(soon)
        case .over:
            let before = over
            over = nil
            begin(before?.invitation, title: current.title.isEmpty ? "" : "\(current.title), continued", people: current.people)
        case .started, .trouble, .quietCall: showMeetings()
        }
    }

    func dismiss() {
        guard let current = offer else { return }
        close(current)
        let now = lastTick ?? Date()
        switch current.kind {
        case .call(let app):
            answered.insert(app)
            refused.insert(app)
        case .next(let app): belongs(app)
        case .ended:
            if let mine = following, mine.ended == nil { following?.kept.formUnion(mine.calls) }
            // From here on it is a meeting without a call.
            following?.ended = nil
            following?.quietFrom = now
        case .silent: following?.quietFrom = now
        case .over: over = nil
        case .upcoming: if let soon { declined.insert(soon.id) }
        case .started, .trouble, .quietCall: break
        }
    }

    /// "Never for this app".
    func mute() {
        if case .call(let app) = offer?.kind, !settings.meetingPromptMutedApps.contains(app) {
            settings.meetingPromptMutedApps.append(app)
        }
        dismiss()
    }

    private func close(_ value: Offer) {
        if news?.offer == value { news = nil } else { asked = nil }
        offer = nil
        isFolded = false
    }

    /// New Meeting in the menu bar: what the calendar knows goes into it, as in the sheet.
    func newMeeting() { begin(currentCalendarMeeting()) }

    private func begin(_ known: CalendarMeeting?) { begin(known, title: known?.title ?? "", people: known?.people ?? []) }

    /// Records, and leaves the call in front.
    private func begin(_ known: CalendarMeeting?, title: String, people: [String]) {
        record(title, people)
        if let id = meetings.activeID, let known {
            invitation = (id, known)
            meetings.setInvitation(id, known)
        }
        guard settings.isOn(.quietStart), !Practice.isOn, meetings.isRecording else { return showMeetings() }
        isQuiet = true
        troubled = []
        tell(Offer(kind: .started, title: title, people: []), seconds: 6)
    }

    /// While no window shows the meeting, what would be said there is said in the panel. Each thing once.
    private func watchQuietMeeting(now: Date) {
        silentFrom = meetings.isCallSilent ? silentFrom ?? now : nil
        guard isQuiet else { return }
        guard meetings.isRecording else { return isQuiet = false }
        guard !DashboardWindow.shared.isShown else { return }
        let problem: String?
        if meetings.isMicrophoneDown {
            problem = "Your microphone stopped. Sotto keeps trying to start it again."
        } else if let capture = meetings.captureProblem {
            problem = capture
        } else {
            problem = nil
        }
        if problem == nil, let silentFrom, now.timeIntervalSince(silentFrom) >= Self.waitsAlone, news == nil, troubled.insert(MeetingController.nothingYet).inserted {
            return news = (Offer(kind: .quietCall(mayNeedPermission: meetings.mayNeedPermission), title: "", people: []), now + 30)
        }
        guard let problem, news == nil, troubled.insert(problem).inserted else { return }
        news = (Offer(kind: .trouble(problem), title: "", people: []), now + 30)
    }

    // MARK: Calendar

    var calendarAllowed: Bool { !Practice.isOn && EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestCalendar() async -> Bool {
        guard !Practice.isOn else { return false }
        return (try? await events.requestFullAccessToEvents()) ?? false
    }

    /// The calendar meeting going on now, for the New Meeting sheet and the call offer.
    func currentCalendarMeeting(now: Date = Date()) -> CalendarMeeting? {
        if let calendar { return calendar(now) }
        return calendarMeetings(from: now.addingTimeInterval(-3 * 3600), to: now.addingTimeInterval(10 * 60))
            .filter { $0.start <= now.addingTimeInterval(10 * 60) }
            .max { $0.start < $1.start }
    }

    /// The next meeting in the calendar within half a day, for Home.
    func nextCalendarMeeting(now: Date = Date()) -> CalendarMeeting? {
        calendarMeetings(from: now, to: now.addingTimeInterval(12 * 3600)).filter { $0.start > now }.min { $0.start < $1.start }
    }

    /// A meeting with a call link that starts within the next minute and has not been offered yet.
    private func upcomingCalendarMeeting(now: Date) -> CalendarMeeting? {
        if let soonInCalendar { return soonInCalendar(now).flatMap { offeredEvents.contains($0.id) ? nil : $0 } }
        return calendarMeetings(from: now, to: now.addingTimeInterval(75)).first {
            $0.hasCallLink && $0.start > now && !offeredEvents.contains($0.id)
        }
    }

    private func calendarMeetings(from: Date, to: Date) -> [CalendarMeeting] {
        guard settings.meetingCalendarEnabled, calendarAllowed else { return [] }
        let now = Date()
        let predicate = events.predicateForEvents(withStart: from, end: to, calendars: nil)
        return events.events(matching: predicate).compactMap { event in
            guard !event.isAllDay, event.endDate > now, event.status != .canceled else { return nil }
            let people = (event.attendees ?? []).filter { !$0.isCurrentUser && $0.participantType == .person }
                .compactMap { CalendarMeeting.personName($0.name) }
            let text = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }
                .joined(separator: " ")
            return CalendarMeeting(
                id: (event.eventIdentifier ?? event.title ?? "") + "\(event.startDate.timeIntervalSince1970)",
                title: event.title ?? "", people: people, start: event.startDate,
                hasCallLink: CalendarMeeting.hasCallLink(in: text), agenda: CalendarMeeting.agenda(from: event.notes),
                series: event.hasRecurrenceRules ? event.calendarItemExternalIdentifier : nil)
        }
    }
}
