import SwiftUI

/// Home in 4.1: one line that says whether dictation works, the last thing
/// that was said, and what is yours to do. Everything else has a page of its own.
struct HomeQuiet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var index: SearchIndex
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var captions: CaptionsController
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus
    @EnvironmentObject private var permissions: Permissions
    @EnvironmentObject private var backups: BackupService
    @EnvironmentObject private var navigation: DashboardNavigation
    @EnvironmentObject private var todos: TodoList

    /// For a picture of a line this Mac is not in.
    var pretended: HomeStatus.Facts?
    /// For a picture of a list longer and later than the practice data has.
    var pretendedList: HomeList?
    /// For a picture of the last dictation, which a meeting would stand in front of.
    var hidesMeetings = false
    /// For a picture of the line about the next meeting.
    var pretendedNext: CalendarMeeting?
    /// For a picture of numbers the practice data does not have.
    var pretendedStats: Store.Stats?
    /// For a picture of days the practice data does not have, and of the one the pointer is on.
    var pretendedDays: [HomeDay]?
    var pointedDay: Date?
    /// For a picture of the row the pointer is on: which one.
    var pointerOn: Int?

    /// With the to-do list switched off: what the notes list under the owner's name, as their page has it.
    @State private var tasks: [PersonPage.Task] = []
    @State private var hasLoaded = false
    /// Ticked here: they stay where they were for a short while, so that a tick can be taken back.
    @State private var ticked: [Ticked] = []
    @State private var adding = ""
    /// The next meeting of the calendar today, when the calendar is used.
    @State private var next: CalendarMeeting?
    @FocusState private var isAdding: Bool
    /// The day it is: the chart ends with it.
    @State private var today = Calendar.current.startOfDay(for: Date())

    typealias Ticked = HomeRows.Ticked

    private struct Reload: Hashable {
        var revision: Int
        var own: String
    }

    private var book: PeopleBook { PeopleBook(terms: store.terms, ownName: settings.meetingName) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                statusLine
                if let next, !meetings.isRecording {
                    Button { plan(next) } label: {
                        Text(HomeWords.next(next.title, at: next.start.formatted(date: .omitted, time: .shortened), with: next.people))
                            .font(.caption)
                            .foregroundStyle(Theme.quiet)
                            .lineLimit(1)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open New Meeting with this title and these people")
                    .padding(.leading, HomeQuiet.wordsEdge)
                    .padding(.top, Theme.Space.s4)
                }
                last
                // Above the tasks: the numbers are seen without scrolling, and the list still begins in a window of 940 by 640.
                if let numbers = numbers() { numbers.padding(.top, Theme.sectionSpacing) }
                tasksBlock
            }
            .padding(Theme.Space.s20)
            .frame(maxWidth: Theme.pageWidth + 2 * Theme.Space.s20, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Home")
        .onAppear { todos.start() }
        // What was ticked leaves a while after the last tick, all at once, and when the window closes.
        .task(id: ticked.map(\.task.id)) {
            guard !ticked.isEmpty else { return }
            try? await Task.sleep(nanoseconds: UInt64(HomeRows.stay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { ticked = [] }
        }
        .onChange(of: navigation.closed) { _, _ in ticked = [] }
        .task {
            // The calendar is the Mac's: the practice copy and a picture have none.
            while !Task.isCancelled {
                today = Calendar.current.startOfDay(for: Date())
                next = pretendedNext ?? (Practice.isOn || pretended != nil ? nil : HomeQuiet.today(model.watcher.nextCalendarMeeting()))
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        .task(id: Reload(revision: index.revision, own: settings.meetingName)) {
            guard !settings.isOn(.todoList) else { return }
            let page = await index.page(book.owner, book)
            guard !Task.isCancelled else { return }
            tasks = page.tasks
            hasLoaded = true
        }
    }

    /// The last thing that was said, or before anything was, what will stand here.
    @ViewBuilder private var last: some View {
        if let thing = lastThing {
            thing.padding(.top, Theme.Space.s16)
        } else if store.meetings.isEmpty {
            Text("The last thing you say and what you take on in meetings show up here.")
                .foregroundStyle(Theme.quiet)
                .padding(.leading, HomeQuiet.wordsEdge)
                .padding(.top, Theme.Space.s8)
        }
    }

    @ViewBuilder private var tasksBlock: some View {
        if list.isReady, !isBare {
            heading
                .padding(.top, Theme.sectionSpacing)
                .padding(.bottom, Theme.Space.s8)
            taskCard
        }
    }

    /// The four numbers and the chart. Nothing to count before the first dictation.
    private func numbers() -> HomeNumbers? {
        guard settings.isOn(.homeNumbers) else { return nil }
        let stats = pretendedStats ?? store.stats
        guard stats.dictations > 0 else { return nil }
        // Asked again when the day changes, so that today is the last bar.
        _ = today
        return HomeNumbers(
            stats: stats, days: pretendedDays ?? store.dailyWords().map { HomeDay(day: $0.day, words: $0.words) }, pointed: pointedDay)
    }

    /// Icon, gap: where the words of the status line and of a task begin.
    static let wordsEdge = Theme.cardPadding + boxWidth + Theme.Space.s8
    /// A checkbox, and what stands in its column.
    static let boxWidth: CGFloat = 16
    static let most = 7

    /// Nothing was ever said: no card and no list.
    private var isBare: Bool { store.meetings.isEmpty && lastDictation == nil && list.open.isEmpty && ticked.isEmpty }

    // MARK: Status line

    private var status: HomeStatus {
        if let pretended { return HomeStatus.make(pretended) }
        var facts = HomeStatus.Facts()
        facts.keys = Hotkeys.dictateDescription
        facts.isRecording = meetings.isRecording
        facts.isMicrophoneDown = meetings.isRecording && meetings.isMicrophoneDown
        facts.callProblem = meetings.captureProblem
        facts.microphone = permissions.microphone == .authorized ? .allowed : permissions.microphone == .notDetermined ? .notAsked : .refused
        facts.wantsPaste = settings.autoPaste
        facts.mayPaste = permissions.accessibility
        facts.speech = models.speech
        facts.wantsCleanup = settings.cleanupEnabled
        facts.cleanup = models.polish
        facts.cleanupSize = HomeStatus.size(of: AppSettings.polishModels.first { $0.id == settings.polishModelID }?.title ?? "")
        facts.hasNoCopy = store.copyProblem != nil
        facts.unreadable = store.unreadableCount
        facts.backupProblem = backups.lastError
        return HomeStatus.make(facts)
    }

    private var statusLine: some View {
        HomeStatusLine(status: status, act: act) {
            if canCaption {
                Button("Captions") { model.captionsWindow?.toggle() }
                    .help(meetings.isRecording ? "Show or hide the words of this meeting as they are said" : "Show what is said on this Mac as words. Nothing is saved.")
            }
            if !meetings.isRecording {
                Button("New Meeting") {
                    navigation.open("meetings")
                    navigation.planningMeeting = true
                }
            }
        }
    }

    /// Captions can be started or shown from here, as from the menu bar.
    private var canCaption: Bool {
        MenuWords.captions(captions, isShown: model.captionsWindow?.isShown ?? false, meetings: meetings.isRecording, settings) != nil
    }

    /// Only a meeting that is still today: tomorrow morning's is no news tonight.
    static func today(_ meeting: CalendarMeeting?, now: Date = Date(), calendar: Calendar = .current) -> CalendarMeeting? {
        guard let meeting, meeting.start > now, calendar.isDate(meeting.start, inSameDayAs: now) else { return nil }
        return meeting
    }

    private func plan(_ meeting: CalendarMeeting) {
        navigation.open("meetings")
        navigation.plannedMeeting = meeting
        navigation.planningMeeting = true
    }

    private func act(_ action: HomeStatus.Action) {
        switch action {
        case .openMeeting: navigation.open("meetings")
        case .allowMicrophone: Task { _ = await permissions.requestMicrophone() }
        case .openMicrophoneSettings: OutputService.openMicrophoneSettings()
        case .allowPaste: OutputService.requestAccessibility()
        // For a Mac where it cannot be allowed: the text is on the clipboard, and that is fine.
        case .onlyCopy: settings.autoPaste = false
        case .loadSpeech: Task { await model.loadSpeechModel() }
        case .downloadCleanup, .loadCleanup: Task { await model.loadPolishModel() }
        case .copyHistory: store.finishUpgrade()
        case .importKey: navigation.open("settings:recoveryKey")
        case .backUp: Task { await backups.backUp() }
        }
    }

    // MARK: The last thing

    private var lastDictation: Dictation? {
        store.items.first { $0.status == .done && !$0.deliveredText.isEmpty && !$0.unreadable }
    }

    /// The meeting being recorded, or whichever is newer: the last dictation or the last meeting.
    private var lastThing: AnyView? {
        if meetings.isRecording, let live = meetings.activeID.flatMap(store.meeting) { return AnyView(liveCard(live)) }
        let meeting = hidesMeetings ? nil : store.meetings.first { !$0.unreadable }
        let ended = meeting.map { min($0.createdAt.addingTimeInterval($0.duration), Date()) }
        if let item = lastDictation, item.createdAt >= ended ?? .distantPast { return AnyView(dictationCard(item)) }
        if let meeting, let ended { return AnyView(meetingCard(meeting, ended: ended)) }
        return nil
    }

    private func card(@ViewBuilder words: () -> some View, @ViewBuilder buttons: () -> some View) -> some View {
        Card {
            HStack(alignment: .center, spacing: Theme.Space.s12) {
                words().frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: Theme.Space.s8) { buttons() }
            }
        }
    }

    private func dictationCard(_ item: Dictation) -> some View {
        card {
            VStack(alignment: .leading, spacing: Theme.Space.s2) {
                Button {
                    navigation.historyChoice = item.id
                    navigation.open("history")
                } label: {
                    Text(item.deliveredText.split(whereSeparator: \.isNewline).joined(separator: " "))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open in History")
                Text(([item.createdAt.relativeDescription] + (item.targetApp.map { ["in \($0)"] } ?? [])).joined(separator: " "))
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
                    .lineLimit(1)
            }
        } buttons: {
            CopyButton(what: "this dictation") { item.deliveredText }.labelStyle(.titleOnly)
            Button("Fix") { navigation.correct(item.id) }
                .help("Fix words and teach them to Sotto")
                .accessibilityLabel("Fix this dictation")
        }
    }

    private func meetingCard(_ meeting: Meeting, ended: Date) -> some View {
        card {
            VStack(alignment: .leading, spacing: Theme.Space.s2) {
                Button { navigation.open("meetings") } label: {
                    Text(meeting.title)
                        .font(.headline)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text(meetings.working[meeting.id] == "Writing notes" ? "Writing notes" : HomeWords.ended(ended.relativeDescription, with: meeting.details.people))
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
                    .lineLimit(1)
            }
        } buttons: {
            Button("Open") { navigation.open("meetings") }.accessibilityLabel("Open the last meeting")
        }
    }

    private func liveCard(_ meeting: Meeting) -> some View {
        let shown = meetings.shown(meeting)
        let lines = Array(shown.segments.spoken.suffix(2))
        return card {
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                VStack(alignment: .leading, spacing: Theme.Space.s2) {
                    Text(meeting.title)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: Theme.Space.s4) {
                        Circle().fill(Theme.recording).frame(width: 8, height: 8).accessibilityHidden(true)
                        TimelineView(.periodic(from: meetings.started ?? meeting.createdAt, by: 1)) { context in
                            Text("Recording, \(formatClock(context.date.timeIntervalSince(meetings.started ?? meeting.createdAt)))")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(Theme.recordingText)
                        }
                    }
                }
                // What was just said, for the word that was missed. The second
                // line of the newest is kept free, so the list below stays put.
                if let newest = lines.last {
                    VStack(alignment: .leading, spacing: 0) {
                        liveLine(lines.count > 1 ? lines.first : nil, in: shown.meeting, isNewest: false)
                        liveLine(newest, in: shown.meeting, isNewest: true)
                    }
                    .padding(.top, Theme.Space.s4)
                    // A new line takes the place of the old one: nothing slides.
                    .transaction { $0.animation = nil }
                }
            }
        } buttons: {
            Button("Open") { navigation.open("meetings") }.accessibilityLabel("Open the meeting being recorded")
        }
    }

    /// One line of the live transcript, with who says it in a column of its own.
    private func liveLine(_ line: MeetingSegment?, in meeting: Meeting, isNewest: Bool) -> some View {
        let who = line.map { $0.speaker == LiveNamer.pending ? "" : meeting.name(for: $0.speaker) } ?? ""
        return HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
            Text(who)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .frame(width: 64, alignment: .leading)
            Text(line?.text ?? " ")
                .foregroundStyle(isNewest ? Color.primary : Theme.quiet)
                .lineLimit(isNewest ? 2 : 1, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Yours to do

    /// What the list is made from. Until the list has a store of its own these
    /// are the tasks the notes give the owner; what was only said is a maybe.
    private var list: HomeList {
        if let pretendedList { return pretendedList }
        if settings.isOn(.todoList) {
            return HomeList(isReady: todos.isReady, open: todos.open.map(HomeTask.init), maybe: todos.maybe.count, older: todos.older.count, canChange: true)
        }
        let open = tasks.filter { $0.origin == .notes && $0.done == nil }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        let recent = Date().addingTimeInterval(-14 * 86_400)
        let maybe = HomeNow.once(tasks).filter { $0.origin == .words && $0.done == nil && $0.date >= recent }.count
        return HomeList(isReady: hasLoaded, open: open.map(HomeTask.init), maybe: maybe)
    }

    /// At most seven open ones, and what was ticked here a moment ago still in its place.
    private var rows: [HomeTask] { HomeRows.shown(open: list.open, ticked: ticked, most: HomeQuiet.most) }

    private var heading: some View {
        let gone = Set(ticked.map(\.task.id))
        let open = list.open.filter { !gone.contains($0.id) }.count
        return HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
            SectionTitle("Yours to do")
            Spacer(minLength: Theme.Space.s12)
            if let undo = todos.undo {
                // Where the link is, so that nothing on the page moves.
                Text(undo.message).font(.callout).foregroundStyle(Theme.quiet)
                Button("Undo") { todos.takeBack() }.buttonStyle(.wordLink).font(.callout)
            } else {
                let link = HomeWords.link(open: open, maybe: list.maybe, older: list.older, most: HomeQuiet.most)
                Button(link.words) {
                    navigation.personPart = .tasks
                    navigation.personFold = link.fold
                    navigation.open(book.owner)
                }
                .buttonStyle(.wordLink)
                .font(.callout)
                .accessibilityLabel(link.fold == nil && !link.words.hasPrefix("All") ? link.words : "\(link.words), on your page")
            }
        }
        .padding(.horizontal, Theme.cardPadding)
    }

    private var taskCard: some View {
        let rows = rows
        return Card(vertical: Theme.Space.s8) {
            VStack(alignment: .leading, spacing: 0) {
                if rows.isEmpty {
                    Text(HomeWords.nothing(maybe: list.maybe, older: list.older)).foregroundStyle(Theme.quiet).padding(.vertical, Theme.Space.s8)
                }
                ForEach(Array(rows.enumerated()), id: \.element.id) { place, task in
                    HomeTaskRow(
                        task: task,
                        setDone: { setDone($0, task) },
                        open: { open(task) }, isUnderPointer: place == pointerOn)
                }
                if list.canChange {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                        Image(systemName: "plus")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: HomeQuiet.boxWidth)
                            .accessibilityHidden(true)
                        TodoField(text: $adding, typing: $isAdding)
                    }
                    .padding(.vertical, Theme.Space.s8)
                    .contentShape(Rectangle())
                    .onTapGesture { isAdding = true }
                }
            }
        }
    }

    private func setDone(_ isDone: Bool, _ task: HomeTask) {
        guard task.item != nil || task.source != nil else { return }
        if isDone {
            var done = task
            done.isDone = true
            ticked.append(Ticked(place: rows.firstIndex { $0.id == task.id } ?? rows.count, task: done))
        } else {
            ticked.removeAll { $0.task.id == task.id }
        }
        if let item = task.item { todos.setDone(isDone, item) } else if let source = task.source { store.setDone(isDone, source) }
    }

    private func open(_ task: HomeTask) {
        guard let id = task.meetingID else { return }
        navigation.meeting = MeetingPlace(id: id, hit: task.hit)
    }
}

/// The line at the top of Home: a sign, one sentence, and at its right a
/// download on its way, the one button that mends it, or what Home offers
/// when all is well.
struct HomeStatusLine<Offers: View>: View {
    let status: HomeStatus
    var act: (HomeStatus.Action) -> Void = { _ in }
    @ViewBuilder var offers: Offers

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
            Group {
                if status.isBusy {
                    // Something is on its way: nothing for the owner to do.
                    ProgressView().controlSize(.small).scaleEffect(0.8)
                } else {
                    Image(systemName: status.isWell ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(status.isWell ? Theme.success : Theme.warning)
                }
            }
            .frame(width: HomeQuiet.boxWidth, height: HomeQuiet.boxWidth)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Space.s2) {
                Text(status.text).lineLimit(status.isWell ? 3 : nil).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                // What mends it, and how many other things wait behind it.
                if status.action != nil || status.progress != nil || !status.more.isEmpty {
                    HStack(alignment: .center, spacing: Theme.Space.s8) {
                        if let share = status.progress {
                            ProgressView(value: share).frame(width: 120).accessibilityLabel("Download")
                        }
                        if let action = status.action {
                            Button(action.title) { act(action) }.buttonStyle(.wordLink)
                        }
                        if let other = status.other {
                            Button(other.title) { act(other) }.buttonStyle(.wordLink)
                        }
                        if let more = status.moreWords {
                            Text(more).foregroundStyle(Theme.quiet).help(status.more.joined(separator: "\n"))
                        }
                    }
                    .font(.callout)
                }
            }
            Spacer(minLength: Theme.Space.s12)
            // Always there, in the same place: nothing that is wrong takes them away.
            offers
        }
        .padding(.horizontal, Theme.cardPadding)
        .frame(minHeight: 24)
    }
}

/// Which rows Yours to do shows.
enum HomeRows {
    /// A task ticked on Home, and the row it stood in.
    struct Ticked {
        var place: Int
        var task: HomeTask
    }

    /// Seconds a ticked row stays after the last tick, as long as an undo elsewhere.
    static let stay: TimeInterval = 10

    /// The open tasks in Home's order, as many as `most`, and the ticked ones in the rows they stood in.
    /// A ticked row is one more row: it never takes the place of an open task.
    static func shown(open: [HomeTask], ticked: [Ticked], most: Int) -> [HomeTask] {
        let gone = Set(ticked.map(\.task.id))
        var rows = Array(HomeWords.inOrder(open.filter { !gone.contains($0.id) }).prefix(most))
        for entry in ticked.sorted(by: { $0.place < $1.place }) { rows.insert(entry.task, at: min(entry.place, rows.count)) }
        return rows
    }
}

/// What Home needs of a task, wherever it is kept.
struct HomeTask: Identifiable {
    var id: String
    /// The note's own words, first letter capital.
    var text: String
    /// "5 days late", "Today", "Thursday", "Jan 4", or nothing.
    var day = ""
    var isLate = false
    var isToday = false
    /// Days from today to its day, below zero when it is over. Nil without a day.
    var ahead: Int?
    var isDone = false
    /// "Garden plan, Dec 28".
    var from = ""
    var meetingID: String?
    var hit: SearchHit?
    /// Where it is kept: in the to-do list, or with that switched off in the notes.
    var item: TodoItem?
    var source: PersonPage.Task?
}

extension HomeTask {
    init(_ item: TodoItem) {
        let day = item.isDone ? "" : item.dayWords()
        self.init(
            id: item.id, text: item.text, day: day, isLate: item.isLate(), isToday: day == "Today", ahead: item.day.flatMap { TodoDay.ahead($0, now: Date()) },
            isDone: item.isDone, from: item.origin(),
            meetingID: item.places.first?.meetingID, hit: item.hit, item: item)
    }
}

extension HomeTask {
    init(_ task: PersonPage.Task) {
        self.init(
            id: task.id, text: task.text.prefix(1).uppercased() + task.text.dropFirst(), isDone: task.done != nil,
            from: "\(task.title), \(shortDate(task.date))", meetingID: task.meetingID, hit: task.hit, source: task)
    }
}

struct HomeList {
    /// False until the tasks have been read: "Nothing to do." would be a guess.
    var isReady = false
    var open: [HomeTask] = []
    /// Lines that only sound like a promise. Never in the list or in a count.
    var maybe = 0
    /// Folded away on the owner's page.
    var older = 0
    /// Tasks can be added, and leave in other ways than a tick.
    var canChange = false
}

/// A meeting opened on top of the page that asked for it, at one of its lines.
struct MeetingPlace: Hashable {
    var id: String
    var hit: SearchHit?
}

/// One task: a box to tick, its words, and its day at the right. Under the
/// pointer, or with the keyboard on it, the day gives way to the menu of the
/// other ways out, so the list itself stays words and days.
private struct HomeTaskRow: View {
    let task: HomeTask
    let setDone: (Bool) -> Void
    let open: () -> Void
    @State var isUnderPointer = false
    @FocusState private var hasKeyboard: Bool

    private var showsMenu: Bool { task.item != nil && !task.isDone && (isUnderPointer || hasKeyboard) }

    private var words: some View {
        Text(task.text)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .strikethrough(task.isDone)
            .foregroundStyle(task.isDone ? Theme.quiet : Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
            Toggle(task.text, isOn: Binding(get: { task.isDone }, set: setDone))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help(task.isDone ? "Mark as open" : "Mark as done")
            if task.meetingID == nil {
                // Typed by the owner: there is no meeting to open.
                words
            } else {
                Button(action: open) { words.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .help(task.from)
                    .accessibilityHint("Opens the meeting")
            }
            ZStack(alignment: .trailing) {
                let day = task.isDone ? "Done" : task.day
                Text(day.isEmpty ? " " : day)
                    .font(.caption.weight(task.isLate && !task.isDone ? .semibold : .regular))
                    .foregroundStyle(task.isDone ? Theme.quiet : task.isLate ? Theme.warning : task.isToday ? Color.primary : Theme.quiet)
                    .lineLimit(1)
                    .fixedSize()
                    .opacity(showsMenu ? 0 : 1)
                    .accessibilityHidden(day.isEmpty)
                if let item = task.item, !task.isDone {
                    MoreMenu("this task") { TodoMenu(item: item) }
                        .focused($hasKeyboard)
                        .opacity(showsMenu ? 1 : 0)
                }
            }
            .padding(.leading, Theme.Space.s4)
        }
        .padding(.vertical, Theme.Space.s8)
        .contentShape(Rectangle())
        .onHover { isUnderPointer = $0 }
        .contextMenu { if let item = task.item { TodoMenu(item: item) } }
    }
}

/// The sentences of Home that are put together from parts.
enum HomeWords {
    /// "Ended 20 minutes ago, with Priya, Marek and 4 more".
    static func ended(_ when: String, with people: [String]) -> String {
        let people = people.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        switch people.count {
        case 0: return "Ended \(when)"
        case 1: return "Ended \(when), with \(people[0])"
        case 2: return "Ended \(when), with \(people[0]) and \(people[1])"
        default: return "Ended \(when), with \(people[0]), \(people[1]) and \(people.count - 2) more"
        }
    }

    /// The word link beside the heading: every open task when the list cannot
    /// show them all, otherwise the way to what may be a task.
    static func link(open: Int, maybe: Int, older: Int = 0, most: Int) -> (words: String, fold: PersonFold?) {
        if open > most { return ("All \(open)", nil) }
        if maybe > 0 { return ("\(maybe) maybe", .maybe) }
        return older > 0 ? ("\(older) older", .older) : ("Your page", nil)
    }

    /// What stands in the card when no task is open: with maybes or older
    /// ones behind the link, "nothing" would not be true.
    static func nothing(maybe: Int, older: Int) -> String {
        if maybe > 0 { return "Nothing certain to do. \(maybe) \(maybe == 1 ? "is" : "are") under Maybe." }
        return older > 0 ? "Nothing new to do. \(older) \(older == 1 ? "is" : "are") under Older." : "Nothing to do."
    }

    /// The order on Home, where only seven rows show: what is due today is
    /// never pushed out by what has been late for weeks. Today, late by up to
    /// a week (the newest first), the days to come, what has no day, and last
    /// what is late by more. Within each the order it came in.
    static func inOrder(_ tasks: [HomeTask]) -> [HomeTask] {
        func group(_ task: HomeTask) -> Int {
            guard let ahead = task.ahead else { return 3 }
            return ahead == 0 ? 0 : ahead > 0 ? 2 : ahead >= -7 ? 1 : 4
        }
        func comesFirst(_ one: HomeTask, _ two: HomeTask) -> Bool {
            let (a, b) = (group(one), group(two))
            if a != b { return a < b }
            switch a {
            case 1, 4: return (one.ahead ?? 0) > (two.ahead ?? 0)
            case 2: return (one.ahead ?? 0) < (two.ahead ?? 0)
            default: return false
            }
        }
        return tasks.enumerated().sorted { comesFirst($0.element, $1.element) || (!comesFirst($1.element, $0.element) && $0.offset < $1.offset) }.map(\.element)
    }

    /// "Next: Budget review at 2:00 PM, with Priya and Marek".
    static func next(_ title: String, at time: String, with people: [String]) -> String {
        let people = people.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let who = people.isEmpty ? "" : people.count == 1 ? ", with \(people[0])" : people.count == 2 ? ", with \(people[0]) and \(people[1])"
            : ", with \(people[0]), \(people[1]) and \(people.count - 2) more"
        let title = title.trimmingCharacters(in: .whitespaces)
        return "Next: \(title.isEmpty ? "a meeting" : title) at \(time)\(who)"
    }
}

/// The one line at the top of Home: ready, or the first thing that needs the owner.
struct HomeStatus: Equatable {
    enum Action: Equatable {
        case openMeeting, allowMicrophone, openMicrophoneSettings, allowPaste, onlyCopy, loadSpeech, downloadCleanup, loadCleanup, copyHistory, importKey, backUp

        var title: String {
            switch self {
            case .openMeeting: return "Open"
            case .allowMicrophone, .allowPaste: return "Allow"
            case .openMicrophoneSettings: return "Open Settings"
            case .onlyCopy: return "Just Copy"
            case .loadSpeech, .loadCleanup, .copyHistory, .backUp: return "Try Again"
            case .downloadCleanup: return "Download"
            case .importKey: return "Import Key"
            }
        }
    }

    enum Microphone { case allowed, notAsked, refused }

    /// Everything the line is decided from.
    struct Facts {
        var keys = ""
        var isRecording = false
        var isMicrophoneDown = false
        /// The sound of the call stopped, in one sentence.
        var callProblem: String?
        var microphone = Microphone.allowed
        var wantsPaste = true
        var mayPaste = true
        var speech = ModelState.ready
        var wantsCleanup = true
        var cleanup = ModelState.ready
        /// "3 GB".
        var cleanupSize: String?
        var hasNoCopy = false
        var unreadable = 0
        var backupProblem: String?
    }

    var isWell = false
    /// The sentences of everything else that is wrong, in their order.
    var more: [String] = []
    /// "and 2 more", for the end of the line.
    var moreWords: String? { more.isEmpty ? nil : "and \(more.count) more" }
    /// A model is on its way: the line waits with the owner, it asks for nothing.
    var isBusy: Bool { !isWell && action == nil }
    var text: String
    var action: Action?
    /// Another way on, for whoever cannot do the first.
    var other: Action?
    /// A download, from 0 to 1, shown where the button would be.
    var progress: Double?

    /// "3 GB" out of "Qwen3.5 4B, best quality (about 3 GB)".
    static func size(of title: String) -> String? {
        guard let found = title.range(of: #"[0-9.]+ GB"#, options: .regularExpression) else { return nil }
        return String(title[found])
    }

    /// One of each line, for pictures and checks.
    static var samples: [(name: String, facts: Facts)] {
        func with(_ change: (inout Facts) -> Void) -> Facts {
            var facts = Facts(keys: "Left \u{2303}\u{2325}", cleanupSize: "3 GB")
            change(&facts)
            return facts
        }
        return [
            ("ready", with { _ in }),
            ("microphone-stopped", with { $0.isRecording = true; $0.isMicrophoneDown = true }),
            ("call-stopped", with { $0.isRecording = true; $0.callProblem = "No sound from the call since 10:42. Trying again." }),
            ("microphone", with { $0.microphone = .notAsked }),
            ("microphone-refused", with { $0.microphone = .refused }),
            ("paste", with { $0.mayPaste = false }),
            ("speech-failed", with { $0.speech = .failed("x") }),
            ("speech-downloading", with { $0.speech = .downloading(0.4) }),
            ("speech-loading", with { $0.speech = .loading }),
            ("cleanup", with { $0.cleanup = .notDownloaded }),
            ("cleanup-downloading", with { $0.cleanup = .downloading(0.4) }),
            ("cleanup-loading", with { $0.cleanup = .loading }),
            ("cleanup-failed", with { $0.cleanup = .failed("x") }),
            ("copy", with { $0.hasNoCopy = true }),
            ("key", with { $0.unreadable = 12 }),
            ("backup", with { $0.backupProblem = "The disk is full." }),
        ]
    }

    /// The first thing that is wrong, in the order it matters while talking,
    /// and how many more there are. One line never hides that there is another.
    static func make(_ facts: Facts) -> HomeStatus {
        let wrong = problems(facts)
        guard var first = wrong.first else {
            let hasKeys = !facts.keys.isEmpty && facts.keys != "No shortcut set"
            return HomeStatus(isWell: true, text: hasKeys ? "Ready. Hold \(facts.keys) and talk." : "Ready. Set a shortcut in Settings to dictate.")
        }
        first.more = wrong.dropFirst().map(\.text)
        return first
    }

    /// Everything that is wrong, each with its own sentence.
    static func problems(_ facts: Facts) -> [HomeStatus] {
        var wrong: [HomeStatus] = []
        if facts.isMicrophoneDown {
            wrong.append(HomeStatus(text: "Your microphone stopped. Your side is not being recorded.", action: .openMeeting))
        }
        if let problem = facts.callProblem { wrong.append(HomeStatus(text: problem, action: .openMeeting)) }
        if facts.microphone != .allowed {
            wrong.append(HomeStatus(
                text: "Sotto cannot hear you until the microphone is allowed.", action: facts.microphone == .notAsked ? .allowMicrophone : .openMicrophoneSettings))
        }
        // Without a speech model there is nothing to copy either: that comes first.
        if case .notDownloaded = facts.speech { wrong.append(HomeStatus(text: "The speech model did not load.", action: .loadSpeech)) }
        if case .failed(let why) = facts.speech { wrong.append(HomeStatus(text: ModelTrouble.onHome(why, .speech), action: .loadSpeech)) }
        var isDownloadSaid = false
        if facts.wantsPaste, !facts.mayPaste {
            var line = HomeStatus(text: "Text is only copied, not pasted, until Accessibility is allowed.", action: .allowPaste, other: .onlyCopy)
            if case .downloading(let share) = facts.speech {
                // Where it is never allowed, the download would not be seen behind it.
                line.text += " The speech model is downloading, \(Int(share * 100))%."
                line.progress = share
                isDownloadSaid = true
            } else if facts.speech == .ready, !facts.keys.isEmpty {
                line.text += " Until then, hold \(facts.keys) and talk."
            }
            wrong.append(line)
        }
        switch facts.speech {
        case .ready, .notDownloaded, .failed: break
        case .downloading(let share):
            if !isDownloadSaid { wrong.append(HomeStatus(text: "Downloading the speech model, \(Int(share * 100))%", progress: share)) }
        case .loading: wrong.append(HomeStatus(text: "Loading the speech model."))
        }
        if facts.wantsCleanup {
            switch facts.cleanup {
            case .ready: break
            case .notDownloaded:
                // Neither is true without a speech model.
                let works = facts.speech != .ready ? "" : facts.keys.isEmpty || facts.keys == "No shortcut set" ? "Dictation works. " : "Hold \(facts.keys) and talk. "
                wrong.append(HomeStatus(text: "\(works)Cleanup is off until its model is downloaded\(facts.cleanupSize.map { " (\($0))" } ?? "").", action: .downloadCleanup))
            case .downloading(let share): wrong.append(HomeStatus(text: "Downloading the cleanup model, \(Int(share * 100))%", progress: share))
            case .loading: wrong.append(HomeStatus(text: "Loading the cleanup model."))
            case .failed(let why): wrong.append(HomeStatus(text: ModelTrouble.onHome(why, .cleanup), action: .loadCleanup))
            }
        }
        if facts.hasNoCopy {
            wrong.append(HomeStatus(text: "No copy of your older history could be written, so edits to notes are lost when you quit.", action: .copyHistory))
        }
        // Before what cannot be read: that one may never end, and a backup that fails is told nowhere else.
        if let problem = facts.backupProblem?.trimmingCharacters(in: .whitespacesAndNewlines), !problem.isEmpty {
            let reason = problem.hasSuffix(".") ? String(problem.dropLast()) : problem
            wrong.append(HomeStatus(text: "The last backup failed: \(reason).", action: .backUp))
        }
        if facts.unreadable > 0 {
            wrong.append(HomeStatus(text: "\(counted(facts.unreadable, "dictation")) cannot be read with the current key.", action: .importKey))
        }
        return wrong
    }
}
