import SwiftUI

/// The practice data on every screen, in small and large windows, light and
/// dark, without showing a window: `--selftest --practice-snapshot <dir>`.
extension SelfTest {
    static func practiceSnapshots(_ model: AppModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = model.store
        let meetings = model.meetings
        let navigation = DashboardWindow.shared.navigation
        let settings = model.settings
        let (name, retention, speech) = (settings.meetingName, settings.meetingAudioRetention, model.models.speech)
        settings.meetingName = Practice.ownName
        settings.meetingAudioRetention = .forever
        model.models.speech = .ready
        let small = NSSize(width: 780, height: 520), usual = NSSize(width: 940, height: 640), large1500 = NSSize(width: 1_500, height: 950)

        func shot(_ name: String, _ size: NSSize, dark: Bool = false, _ view: some View) async {
            let look = AnyView(view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light))
            let window = stage(look, size: size, dark: dark)
            try? await Task.sleep(nanoseconds: 900_000_000)
            capture(window, to: folder.appendingPathComponent("\(name)-\(Int(size.width))\(dark ? "-dark" : "").png"))
            window.orderOut(nil)
        }
        func tab(_ tab: DashboardTab) -> some View { DashboardWindow.shared.makeRootView(tab: tab) }
        func wait(_ done: () -> Bool) async {
            for _ in 0..<100 where !done() { try? await Task.sleep(nanoseconds: 100_000_000) }
        }

        // An app nobody used yet.
        for item in [DashboardTab.search, .meetings, .history, .dictionary, .home] { await shot("empty-\(item.rawValue)", usual, tab(item)) }
        await shot("empty-you", usual, DashboardWindow.shared.environment(PersonView(person: PeopleBook(terms: [], ownName: Practice.ownName).person(named: "Me")!)))
        meetings.startPretend()
        await shot("empty-live", usual, tab(.meetings))
        meetings.stop()
        await wait { !meetings.isBusy }
        store.meetings.forEach { store.deleteMeeting($0.id) }

        PracticeData.fill(model)
        // Two voices at the microphone, and a pause in the middle.
        meetings.startPretend(at: 29)
        await wait { meetings.liveView?.askMe.count == 2 }
        await shot("live-question", small, tab(.meetings))
        await shot("live-question", usual, tab(.meetings))
        // The meeting at hand on Home, in the line of a status that is well.
        func home(_ facts: HomeStatus.Facts) -> some View {
            DashboardWindow.shared.environment(NavigationStack { HomeQuiet(pretended: facts) })
        }
        let well = HomeStatus.samples[0].facts
        var recording = well
        recording.isRecording = true
        await shot("home-live", small, home(recording))
        await shot("home-live", usual, dark: true, home(recording))
        let live = meetings.activeID ?? ""
        meetings.stop()
        await wait { !meetings.isBusy }
        func voices() -> some View {
            DashboardWindow.shared.environment(VStack { if let meeting = store.meeting(live) { VoicesCard(meeting: meeting) } }.padding(20))
        }
        let narrow = NSSize(width: 460, height: 640)
        check("the question is asked after the call too", store.meeting(live).map { meetings.voicesToChoose($0).count } == 2)
        await shot("after-question", narrow, voices())
        meetings.noneIsMe(live)
        check("none of these is me takes it away", store.meeting(live).map { meetings.voicesToChoose($0).isEmpty } == true)
        await shot("after-none", narrow, voices())
        store.deleteMeeting(live)

        // The narrowest a meeting gets next to its list, and one that was corrected.
        if let id = store.segments(of: PracticeMeeting.shedID).first(where: { store.meeting(PracticeMeeting.shedID)?.details.unsure?.contains($0.id) == true })?.id {
            meetings.moveLines(PracticeMeeting.shedID, [id], to: "s2")
        }
        for id in ["practice-long", PracticeMeeting.shedID] {
            guard let meeting = store.meeting(id) else { continue }
            for width in [380.0, 440] {
                await shot("detail-\(id)", NSSize(width: width, height: 1_500), DashboardWindow.shared.environment(MeetingDetail(meeting: meeting) {}))
            }
        }
        if let item = store.items.first {
            await shot("history-detail", NSSize(width: 480, height: 640), DashboardWindow.shared.environment(DictationDetail(item: item) {}))
        }

        // Home when nothing needs doing, every group of Settings, a corrected dictation, and a sitting.
        let (paste, cleanup) = (settings.autoPaste, settings.cleanupEnabled)
        (settings.autoPaste, settings.cleanupEnabled) = (false, false)
        await shot("home-ready", small, home(well))
        await shot("home-ready", usual, dark: true, home(well))
        await shot("home-ready", large1500, home(well))
        // Every line Home can begin with, as narrow as the page gets.
        let lines = VStack(spacing: Theme.Space.s8) {
            ForEach(HomeStatus.samples, id: \.name) { sample in
                HomeStatusLine(status: HomeStatus.make(sample.facts)) { Button("Captions") {}; Button("New Meeting") {} }
            }
        }
        .padding(.vertical, Theme.Space.s20)
        await shot("home-status", NSSize(width: 560, height: 900), lines)
        await shot("home-status", NSSize(width: 560, height: 900), dark: true, lines)
        // Three things wrong at once, the next meeting of the calendar, and only older tasks left.
        var several = well
        (several.cleanup, several.unreadable, several.backupProblem) = (.notDownloaded, 12, "The disk is full.")
        let budget = CalendarMeeting(id: "next", title: "Budget review", people: ["Priya", "Marek"], start: Date().addingTimeInterval(7_200), hasCallLink: false)
        await shot("home-several", small, DashboardWindow.shared.environment(NavigationStack {
            HomeQuiet(pretended: several, pretendedList: HomeList(isReady: true, older: 9, canChange: true), hidesMeetings: true, pretendedNext: budget)
        }))
        await shot("home-next", small, DashboardWindow.shared.environment(NavigationStack { HomeQuiet(pretended: well, pretendedNext: budget) }))
        // More to do than fits, long words, every kind of day, and the last dictation in front.
        func task(_ id: Int, _ text: String, _ day: String = "", late: Bool = false, done: Bool = false) -> HomeTask {
            HomeTask(id: "t\(id)", text: text, day: day, isLate: late, isToday: day == "Today", isDone: done, from: "Launch planning, Dec 28")
        }
        let much = HomeList(isReady: true, open: [
            task(1, "Send Priya the revised greenhouse quote", "5 days late", late: true),
            task(2, "Call the builder about the shed roof", "1 day late", late: true),
            task(3, "Redo the pricing page before the beta", "Today"),
            task(4, "Compare the two roof offers and tell \(PracticeData.longName) which one we take, with the delivery dates and what each of them leaves out of the price", "Thursday"),
            task(5, "Print the price list for the market stall", "Jan 4"),
            task(6, "Book the ferry", "Jan 4, 2028", done: true),
            task(7, "Find the drawings"),
        ] + (8...12).map { task($0, "Task \($0)") }, maybe: 3)
        func full(_ list: HomeList) -> some View {
            DashboardWindow.shared.environment(NavigationStack { HomeQuiet(pretended: well, pretendedList: list, hidesMeetings: true) })
        }
        for (size, dark) in [(small, false), (usual, true), (large1500, false)] { await shot("home-much", size, dark: dark, full(much)) }
        // The four numbers and the chart: as they are, very large ones, the pointer on a day, and during a meeting.
        var large = Store.Stats()
        (large.dictations, large.words, large.speakingSeconds) = (88_412, 1_204_388, 1_043_382)
        var counted = Store.Stats()
        (counted.dictations, counted.words, counted.speakingSeconds) = (397, 12_239, 5_040)
        let midnight = Calendar.current.startOfDay(for: Date())
        let fortnight = [0, 240, 20, 0, 0, 110, 180, 95, 0, 610, 0, 0, 465, 130].enumerated().map {
            HomeDay(day: Calendar.current.date(byAdding: .day, value: $0.offset - 13, to: midnight)!, words: $0.element)
        }
        func numbers(_ stats: Store.Stats? = nil, list: HomeList? = nil, days: [HomeDay]? = nil, pointed: Date? = nil) -> some View {
            DashboardWindow.shared.environment(NavigationStack {
                HomeQuiet(pretended: well, pretendedList: list, pretendedStats: stats ?? counted, pretendedDays: days ?? fortnight, pointedDay: pointed)
            })
        }
        for (size, dark) in [(small, false), (usual, true), (large1500, false)] { await shot("home-numbers", size, dark: dark, numbers(list: much)) }
        await shot("home-numbers-large", small, numbers(large, list: much))
        await shot("home-numbers-pointer", small, numbers(pointed: fortnight[9].day))
        await shot("home-numbers-pointer-edge", small, numbers(pointed: fortnight[13].day))
        await shot("home-numbers-no-days", small, numbers(days: fortnight.map { HomeDay(day: $0.day, words: 0) }))
        // What a window of 780 leaves beside the sidebar and under the toolbar, with the pointer on the second day.
        await shot("home-numbers-narrowest", NSSize(width: 600, height: 500), numbers(pointed: fortnight[1].day))
        meetings.startPretend(at: 29)
        await wait { (meetings.activeID.map { store.segments(of: $0).count } ?? 0) >= 2 }
        await shot("home-numbers-meeting", small, numbers())
        meetings.stop()
        await wait { !meetings.isBusy }
        if let id = store.meetings.first(where: { $0.details.title.isEmpty })?.id { store.deleteMeeting(id) }
        await shot("home-nothing-to-do", small, full(HomeList(isReady: true, canChange: true)))
        // The practice list itself, with the pointer on its second row.
        await shot("home-pointer", small, DashboardWindow.shared.environment(NavigationStack { HomeQuiet(pretended: well, pointerOn: 1) }))
        (settings.autoPaste, settings.cleanupEnabled) = (paste, cleanup)
        for group in SettingsGroup.allCases {
            navigation.settingsTarget = group.rawValue
            await shot("settings-\(group.rawValue)", NSSize(width: 780, height: 1_100), tab(.settings))
        }
        navigation.settingsTarget = nil
        // A word that only switches have: what is found is the switch itself.
        await shot("settings-search", NSSize(width: 780, height: 520), DashboardWindow.shared.environment(NavigationStack { SettingsView(search: "home") }))
        for (name, id) in [("history-kept", "practice-screens-2"), ("history-part", "practice-screens-7")] {
            guard let item = store.item(id) else { continue }
            await shot(name, NSSize(width: 520, height: 640), DashboardWindow.shared.environment(DictationDetail(item: item, opensChanges: true) {}))
            await shot(name, NSSize(width: 520, height: 640), dark: true, DashboardWindow.shared.environment(DictationDetail(item: item) {}))
        }
        if let item = store.item("practice-screens-3") {
            await shot("history-corrected", NSSize(width: 520, height: 900), DashboardWindow.shared.environment(DictationDetail(item: item) {}))
            await shot("history-corrected", NSSize(width: 520, height: 900), dark: true, DashboardWindow.shared.environment(DictationDetail(item: item) {}))
        }
        if let item = store.item("practice-screens-3") {
            // What Clean Up Again made of a dictation the owner corrected waits beside the correction.
            model.controller.offers[item.id] = item.rawText.prefix(1).uppercased() + item.rawText.dropFirst() + "."
            await shot("history-offer", NSSize(width: 520, height: 900), DashboardWindow.shared.environment(DictationDetail(item: item) {}))
            await shot("history-offer", NSSize(width: 520, height: 900), dark: true, DashboardWindow.shared.environment(DictationDetail(item: item) {}))
            model.controller.offers[item.id] = nil
        }
        // Two deletes that can still be taken back.
        store.items.prefix(2).forEach { PendingDelete.shared.delete($0, in: store, after: 600) }
        await shot("history-deleted", small, tab(.history))
        await shot("history-deleted", usual, dark: true, tab(.history))
        while PendingDelete.shared.undo() != nil {}
        // The three screens of the last round in the looks the tabs below leave out.
        for item in [DashboardTab.history, .settings, .review] {
            await shot(item.rawValue, small, dark: true, tab(item))
            await shot(item.rawValue, usual, tab(item))
        }
        // What's New from top to bottom, folded and with everything open.
        await shot("review-whole", NSSize(width: 780, height: 2_600), tab(.review))
        await shot("review-whole", NSSize(width: 780, height: 2_600), dark: true, tab(.review))
        await shot("review-open", NSSize(width: 780, height: 5_200), DashboardWindow.shared.environment(ReviewView(allOpen: true)))
        model.choices.begin(BlindChoices.madeUp)
        await shot("which-is-better", NSSize(width: 760, height: 420), DashboardWindow.shared.environment(BlindSheet()))
        await shot("which-is-better", NSSize(width: 760, height: 420), dark: true, DashboardWindow.shared.environment(BlindSheet()))

        let book = PeopleBook(terms: store.terms, ownName: Practice.ownName)
        for (size, dark) in [(small, false), (large1500, false), (usual, true)] {
            for item in [DashboardTab.home, .meetings, .history, .dictionary, .settings, .review, .trials, .quality] { await shot(item.rawValue, size, dark: dark, tab(item)) }
            navigation.searchText = "roof"
            await shot("search", size, dark: dark, tab(.search))
            navigation.searchText = ""
            if let person = book.person(named: "Dana Lopez") {
                await shot("person", size, dark: dark, DashboardWindow.shared.environment(PersonView(person: person, part: .tasks)))
            }
            await shot("you", size, dark: dark, DashboardWindow.shared.environment(PersonView(person: book.owner, part: .tasks)))
        }

        navigation.tab = .home
        meetings.savedSource = nil
        meetings.savedTranscript = nil
        store.meetings.forEach { store.deleteMeeting($0.id) }
        store.items.forEach { store.delete($0.id) }
        store.deleteTerms(Set(store.terms.map(\.id)))
        settings[.trials] = []
        model.trials.madeUp = [:]
        (settings.meetingName, settings.meetingAudioRetention, model.models.speech) = (name, retention, speech)
        print("practice snapshots: \(folder.path)")
    }
}
