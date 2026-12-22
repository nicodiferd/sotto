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

/// Decides when to offer recording, from which call apps have the microphone
/// open. Pure state, so the rules can be tested without a call.
struct CallWatch {
    enum Event: Equatable {
        /// A call has been going for a few seconds: offer to record it.
        case callStarted(app: String)
        /// The app let go of the microphone.
        case callEnded(app: String)
    }

    /// An app has to hold the microphone this long before it counts as a call.
    static let settle: TimeInterval = 4
    /// A browser has to hold it longer, and play sound too: voice typing and
    /// voice search only listen, a call does both.
    static let browserSettle: TimeInterval = 8

    private var since: [String: Date] = [:]
    private var announced = Set<String>()

    mutating func update(using apps: Set<String>, playing: Set<String> = [], now: Date) -> [Event] {
        var events: [Event] = []
        for app in apps where since[app] == nil { since[app] = now }
        for app in Array(since.keys) where !apps.contains(app) {
            since[app] = nil
            if announced.remove(app) != nil { events.append(.callEnded(app: app)) }
        }
        for (app, start) in since where !announced.contains(app) {
            let browser = CallApps.browsers.contains(app)
            guard now.timeIntervalSince(start) >= (browser ? Self.browserSettle : Self.settle),
                !browser || playing.contains(app)
            else { continue }
            announced.insert(app)
            events.append(.callStarted(app: app))
        }
        return events.sorted { "\($0)" < "\($1)" }
    }
}

/// What the calendar says about the meeting happening now or about to start.
struct CalendarMeeting: Equatable {
    var id: String
    var title: String
    var people: [String]
    var start: Date
    var hasCallLink: Bool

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

/// Watches for calls and calendar meetings and offers to record them. It
/// never starts a recording on its own.
@MainActor
final class MeetingWatcher: ObservableObject {
    struct Offer: Equatable {
        enum Kind: Equatable {
            case call(app: String)
            case upcoming
            case ended(app: String)
        }
        var kind: Kind
        var title: String
        var people: [String]

        var headline: String {
            switch kind {
            case .call(let app): return title.isEmpty ? "A call started in \(app)" : title
            case .upcoming: return title
            case .ended: return "The call seems to have ended"
            }
        }

        var detail: String {
            switch kind {
            case .call(let app):
                if !people.isEmpty { return "With \(people.prefix(3).joined(separator: ", ")). Record it?" }
                return title.isEmpty ? "Record this meeting?" : "In \(app). Record it?"
            case .upcoming:
                return people.isEmpty
                    ? "Starts in a minute. Record it?"
                    : "Starts in a minute, with \(people.prefix(3).joined(separator: ", ")). Record it?"
            case .ended:
                return "Stop recording and write the notes?"
            }
        }
    }

    @Published private(set) var offer: Offer?

    private let meetings: MeetingController
    private let dictation: DictationController
    private let settings: AppSettings
    private lazy var events = EKEventStore()
    private var watch = CallWatch()
    private var timer: Timer?
    /// The call app whose call is being recorded because the user said yes.
    private var recordingFor: String?
    private var offeredEvents = Set<String>()
    private var hideOffer: Task<Void, Never>?

    init(meetings: MeetingController, dictation: DictationController, settings: AppSettings) {
        self.meetings = meetings
        self.dictation = dictation
        self.settings = settings
    }

    func start() {
        guard !Practice.isOn else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard settings.meetingPromptEnabled else {
            if offer != nil { offer = nil }
            watch = CallWatch()
            return
        }
        let now = Date()
        let sound = CallApps.activity()
        for event in watch.update(using: sound.recording, playing: sound.playing, now: now) {
            switch event {
            case .callStarted(let app):
                // Sotto's own dictation opens the microphone too; a browser
                // or chat app listening for that moment is not a call.
                guard !meetings.isRecording, !dictation.isRecording,
                    !settings.meetingPromptMutedApps.contains(app)
                else { continue }
                let known = currentCalendarMeeting(now: now)
                if let known { offeredEvents.insert(known.id) }
                show(Offer(kind: .call(app: app), title: known?.title ?? "", people: known?.people ?? []))
            case .callEnded(let app):
                if case .call(let offered) = offer?.kind, offered == app { offer = nil }
                if recordingFor == app, meetings.isRecording {
                    show(Offer(kind: .ended(app: app), title: "", people: []))
                }
                if recordingFor == app, !meetings.isRecording { recordingFor = nil }
            }
        }
        if offer == nil, !meetings.isRecording, let soon = upcomingCalendarMeeting(now: now) {
            offeredEvents.insert(soon.id)
            show(Offer(kind: .upcoming, title: soon.title, people: soon.people))
        }
    }

    private func show(_ value: Offer) {
        offer = value
        hideOffer?.cancel()
        // An offer nobody answers goes away on its own.
        hideOffer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 45 * 1_000_000_000)
            guard let self, !Task.isCancelled, self.offer == value else { return }
            self.offer = nil
        }
    }

    /// Shows an offer without a call (self-test screenshots).
    func preview(_ value: Offer) { offer = value }

    // MARK: Answers

    func accept() {
        guard let current = offer else { return }
        offer = nil
        switch current.kind {
        case .ended:
            recordingFor = nil
            meetings.stop()
        case .call(let app):
            recordingFor = app
            meetings.start(title: current.title, people: current.people.joined(separator: ", "), fromCalendar: true)
            DashboardWindow.shared.show(.meetings)
        case .upcoming:
            meetings.start(title: current.title, people: current.people.joined(separator: ", "), fromCalendar: true)
            DashboardWindow.shared.show(.meetings)
        }
    }

    func dismiss() {
        if case .ended = offer?.kind { recordingFor = nil }
        offer = nil
    }

    /// "Never for this app".
    func mute() {
        if case .call(let app) = offer?.kind, !settings.meetingPromptMutedApps.contains(app) {
            settings.meetingPromptMutedApps.append(app)
        }
        offer = nil
    }

    // MARK: Calendar

    var calendarAllowed: Bool { !Practice.isOn && EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestCalendar() async -> Bool {
        guard !Practice.isOn else { return false }
        return (try? await events.requestFullAccessToEvents()) ?? false
    }

    /// The calendar meeting going on now, for the New Meeting sheet and the call offer.
    func currentCalendarMeeting(now: Date = Date()) -> CalendarMeeting? {
        calendarMeetings(from: now.addingTimeInterval(-3 * 3600), to: now.addingTimeInterval(10 * 60))
            .filter { $0.start <= now.addingTimeInterval(10 * 60) }
            .max { $0.start < $1.start }
    }

    /// A meeting with a call link that starts within the next minute and has not been offered yet.
    private func upcomingCalendarMeeting(now: Date) -> CalendarMeeting? {
        calendarMeetings(from: now, to: now.addingTimeInterval(75)).first {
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
                hasCallLink: CalendarMeeting.hasCallLink(in: text))
        }
    }
}
