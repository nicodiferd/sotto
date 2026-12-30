import Charts
import SwiftUI

/// Home in 4.0: what was just said, what is yours to do and the meeting at
/// hand, each with something to press. Setup is one quiet line while all is well.
struct HomeNow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var index: SearchIndex
    @EnvironmentObject private var controller: DictationController
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus
    @EnvironmentObject private var permissions: Permissions
    @EnvironmentObject private var backups: BackupService
    @EnvironmentObject private var navigation: DashboardNavigation

    /// The owner's action items, as their own page has them.
    @State private var tasks: [PersonPage.Task] = []
    /// Ticked here, so that they stay in sight and can be unticked.
    @State private var ticked = Set<String>()
    @State private var next: CalendarMeeting?
    @State private var microphone = ""
    @State private var copied: String?

    private var book: PeopleBook { PeopleBook(terms: store.terms, ownName: settings.meetingName) }

    private struct Reload: Hashable {
        var revision: Int
        var own: String
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if store.unreadableCount > 0 {
                    WarningLabel("\(counted(store.unreadableCount, "dictation")) cannot be read with the current key. Import the recovery key they were made with under Settings, Privacy.")
                }
                if store.copyProblem != nil {
                    HStack(alignment: .firstTextBaseline) {
                        WarningLabel(Store.noCopy)
                        Spacer(minLength: 8)
                        Button("Try Again") { store.finishUpgrade() }
                    }
                }
                if AppModel.shared.backups.hasNoCopyFromBefore4, !settings[.knowsOfNoCopy] {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Store.neverCopied).foregroundStyle(Theme.quiet)
                        Spacer(minLength: 8)
                        Button("OK") { settings[.knowsOfNoCopy] = true }
                    }
                }
                setup
                recent
                todo
                meeting
                numbers
            }
            .padding(20)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Home")
        .task(id: Reload(revision: index.revision, own: settings.meetingName)) {
            let page = await index.page(book.owner, book)
            guard !Task.isCancelled else { return }
            tasks = HomeNow.once(page.tasks).sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        }
        .task {
            next = model.watcher.nextCalendarMeeting()
            let chosen = Microphones.wanted(settings)
            microphone = Practice.isOn ? "MacBook Microphone"
                : chosen.isEmpty ? "the system\u{2019}s microphone" : AudioDevices.inputs().first { $0.uid == chosen }?.name ?? "the system\u{2019}s microphone"
        }
    }

    /// Something the owner said they would do, and that the notes list as well, is one thing: shown once, the way the notes put it.
    static func once(_ tasks: [PersonPage.Task]) -> [PersonPage.Task] {
        func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 4 }.map(String.init))
        }
        let noted = tasks.filter { $0.origin == .notes }.map { (meeting: $0.meetingID, words: words($0.text)) }
        return tasks.filter { task in
            guard task.origin == .words else { return true }
            let said = words(task.text)
            return !noted.contains { $0.meeting == task.meetingID && !$0.words.isEmpty && $0.words.intersection(said).count * 2 >= $0.words.count }
        }
    }

    // MARK: Setup

    @ViewBuilder private var setup: some View {
        let problems = SetupList.problems(settings: settings, models: models, permissions: permissions)
        if problems.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success).accessibilityHidden(true)
                Text("Ready. Hold \(Hotkeys.dictateDescription) and talk, or tap twice.\(microphone.isEmpty ? "" : " Listening on \(microphone).")")
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("What\u{2019}s New in \(Review.version)") { navigation.open("review") }
                    .buttonStyle(.wordLink)
            }
            .font(.callout)
            .accessibilityElement(children: .contain)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(problems.count == 1 ? "One thing before you can dictate" : "\(problems.count) things before you can dictate")
                Card { SetupList(onlyProblems: true) }
            }
        }
    }

    // MARK: Last dictations

    private var recent: some View {
        let items = Array(store.items.lazy.filter { $0.status == .done && !$0.deliveredText.isEmpty && !$0.unreadable }.prefix(3))
        return VStack(alignment: .leading, spacing: 8) {
            heading("Last dictations", link: items.isEmpty ? nil : "History") { navigation.open("history") }
            Card {
                if items.isEmpty {
                    Text("Hold \(Hotkeys.dictateDescription) and say something. It lands where your cursor is, and here.")
                        .foregroundStyle(Theme.quiet)
                } else {
                    VStack(spacing: 10) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider() }
                            dictation(item)
                        }
                    }
                }
            }
        }
    }

    private func dictation(_ item: Dictation) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.deliveredText.replacingOccurrences(of: "\n", with: " "))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(([item.createdAt.relativeDescription] + (item.targetApp.map { ["in \($0)"] } ?? [])).joined(separator: " "))
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(copied == item.id ? "Copied" : "Copy") {
                OutputService.copy(item.deliveredText)
                copied = item.id
                Task {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    if copied == item.id { copied = nil }
                }
            }
            .accessibilityLabel("Copy this dictation")
            Button("Fix") { navigation.correct(item.id) }
                .help("Correct what Sotto got wrong, and teach it the words")
                .accessibilityLabel("Fix this dictation")
        }
        .controlSize(.small)
    }

    // MARK: Yours to do

    @ViewBuilder private var todo: some View {
        let open = tasks.filter { $0.done == nil || ticked.contains($0.id) }
        if !store.meetings.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                heading("Yours to do", link: open.count > 4 ? "All \(open.count)" : open.isEmpty ? nil : "Your page") { navigation.open(book.owner) }
                Card {
                    if open.isEmpty {
                        Text("Nothing open. What you take on in a meeting shows up here.")
                            .foregroundStyle(Theme.quiet)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(open.prefix(4)) { task in
                                Toggle(isOn: Binding(
                                    get: { task.done != nil },
                                    set: { done in
                                        if done { ticked.insert(task.id) }
                                        store.setDone(done, task)
                                    })
                                ) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(task.origin == .words ? "\u{201C}\(task.text)\u{201D}" : task.text.prefix(1).uppercased() + task.text.dropFirst())
                                            .lineLimit(2)
                                            .strikethrough(task.done != nil)
                                            .foregroundStyle(task.done == nil ? Color.primary : Theme.quiet)
                                        Text("\(task.title), \(task.date.formatted(.dateTime.month(.abbreviated).day()))")
                                            .font(.caption)
                                            .foregroundStyle(Theme.quiet)
                                            .lineLimit(1)
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .help(task.done == nil ? "Mark as done" : "Mark as open")
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Meeting

    private var meeting: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Meeting", link: nil) {}
            Card {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(meetingLine.title).lineLimit(1)
                        Text(meetingLine.detail)
                            .font(.caption)
                            .foregroundStyle(Theme.quiet)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if meetings.isRecording || !store.meetings.isEmpty {
                        Button("Open") { navigation.open("meetings") }
                            .accessibilityLabel(meetings.isRecording ? "Open the meeting being recorded" : "Open the last meeting")
                    }
                    if !meetings.isRecording {
                        Button("New Meeting") {
                            navigation.open("meetings")
                            navigation.planningMeeting = true
                        }
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private var meetingLine: (title: String, detail: String) {
        if meetings.isRecording, let live = meetings.activeID.flatMap(store.meeting) {
            return (live.details.title.isEmpty ? "A meeting is being recorded" : live.details.title, "Recording since \(live.createdAt.formatted(date: .omitted, time: .shortened))")
        }
        if let next {
            let people = next.people.isEmpty ? "" : ", with \(next.people.prefix(3).joined(separator: ", "))"
            return (next.title.isEmpty ? "Next meeting" : next.title, "Next, at \(next.start.formatted(date: .omitted, time: .shortened))\(people)")
        }
        if let last = store.meetings.first {
            let people = last.details.people.isEmpty ? "" : ", with \(last.details.people.prefix(3).joined(separator: ", "))"
            return (last.details.title.isEmpty ? "Untitled meeting" : last.details.title, "Last, \(last.createdAt.relativeDescription)\(people)")
        }
        return ("No meetings yet", "Record a call or a talk in the room, and get notes with who said what.")
    }

    // MARK: Numbers

    private var numbers: some View {
        let stats = store.stats
        let days = store.dailyWords()
        return VStack(alignment: .leading, spacing: 8) {
            heading("Last 14 days", link: settings.isOn(.quality) ? "Quality" : nil) { navigation.open("quality") }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text(stats.dictations == 0
                        ? "Words per day appear here after your first dictation."
                        : "\(counted(stats.words, "word")) in \(counted(stats.dictations, "dictation")), \(formatDuration(stats.speakingSeconds)) of talking, about \(formatDuration(stats.minutesSaved * 60)) less than typing them.")
                        .monospacedDigit()
                        .foregroundStyle(stats.dictations == 0 ? Theme.quiet : Color.primary)
                    if days.contains(where: { $0.words > 0 }) {
                        Chart(days, id: \.day) { entry in
                            BarMark(x: .value("Day", entry.day, unit: .day), y: .value("Words", entry.words))
                                .foregroundStyle(Theme.accentText)
                                .cornerRadius(2)
                        }
                        .chartXAxis {
                            AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                            }
                        }
                        .frame(height: 96)
                        .accessibilityLabel("Words dictated per day over the last 14 days")
                    }
                    Divider()
                    HStack(spacing: 8) {
                        if let error = backups.lastError {
                            WarningLabel("The last backup failed: \(error)")
                        } else {
                            Text(backupLine).foregroundStyle(Theme.quiet)
                        }
                        Spacer(minLength: 8)
                        if backups.isRunning { ProgressView().controlSize(.small) }
                        Button("Back Up Now") { Task { await backups.backUp() } }
                            .controlSize(.small)
                            .disabled(backups.isRunning || (store.items.isEmpty && store.meetings.isEmpty))
                    }
                    .font(.callout)
                }
            }
        }
    }

    private var backupLine: String {
        guard settings.backupsEnabled else { return "Backups are off." }
        guard let last = backups.lastBackup else { return "Encrypted on this Mac. The first backup is made after your first dictation." }
        return "Encrypted on this Mac, backed up \(last.relativeDescription)."
    }

    private func heading(_ title: String, link: String?, action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline) {
            SectionTitle(title)
            Spacer()
            if let link {
                Button(link, action: action)
                    .buttonStyle(.wordLink)
                    .font(.callout)
                    .accessibilityLabel("\(link), from \(title)")
            }
        }
    }
}
