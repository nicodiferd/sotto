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
        let small = NSSize(width: 780, height: 520), usual = NSSize(width: 940, height: 640), large = NSSize(width: 1_500, height: 950)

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

        let book = PeopleBook(terms: store.terms, ownName: Practice.ownName)
        for (size, dark) in [(small, false), (large, false), (usual, true)] {
            for item in [DashboardTab.home, .meetings, .history, .dictionary, .settings] { await shot(item.rawValue, size, dark: dark, tab(item)) }
            navigation.searchText = "roof"
            await shot("search", size, dark: dark, tab(.search))
            navigation.searchText = ""
            if let person = book.person(named: "Dana Lopez") {
                await shot("person", size, dark: dark, DashboardWindow.shared.environment(PersonView(person: person, part: .tasks)))
            }
        }

        navigation.tab = .home
        meetings.savedSource = nil
        meetings.savedTranscript = nil
        store.meetings.forEach { store.deleteMeeting($0.id) }
        store.items.forEach { store.delete($0.id) }
        store.deleteTerms(Set(store.terms.map(\.id)))
        (settings.meetingName, settings.meetingAudioRetention, model.models.speech) = (name, retention, speech)
        print("practice snapshots: \(folder.path)")
    }
}
