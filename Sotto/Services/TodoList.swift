import Combine
import Foundation

/// What is to do, ready to show: Home and the owner's page read the lists and
/// call the functions, and nothing else.
///
/// It follows the meetings by itself. What the owner decided is saved and holds
/// when notes are written again, a name changes or a line is cut.
@MainActor
final class TodoList: ObservableObject {
    /// What can be taken back, and the line that says so.
    struct Undo: Equatable {
        var message: String
        fileprivate var before: [Todo]
        fileprivate var round: Int
    }

    @Published private(set) var lists = TodoLists()
    /// False until the meetings have been read once: "Nothing to do" would be a guess.
    @Published private(set) var isReady = false
    /// Rows of the notes that the transcript does not bear out, by meeting: a maybe, whoever wrote them.
    @Published private(set) var doubts: [String: Set<String>] = [:]
    /// False until every meeting was looked at once.
    private var knowsDoubts = false
    /// For ten seconds after something left the list.
    @Published private(set) var undo: Undo?

    /// Certain and open, in the order to show them. The number to show is `open.count`.
    var open: [TodoItem] { lists.open }
    /// A quiet "3 maybe", never in a count.
    var maybe: [TodoItem] { lists.maybe }
    var older: [TodoItem] { lists.older }
    var done: [TodoItem] { lists.done }
    /// Put off until a day.
    var later: [TodoItem] { lists.later }

    private let store: Store
    private let settings: AppSettings
    private let finder = TodoFinder()
    private var watching: Set<AnyCancellable> = []
    private var hits: [String: SearchHit] = [:]
    /// Goes up with every change to a meeting, a name or a note.
    private var changes = 0
    private var synced = -1
    private var running: Task<Void, Never>?
    private var round = 0
    /// Called when the owner decided something about a task of these meetings.
    var onDecision: (Set<String>) -> Void = { _ in }
    /// Tests have a clock of their own.
    var now: () -> Date = Date.init
    /// Another Sotto has the history open: nothing is written.
    var mayWrite: () -> Bool = { !OnlyOne.isAside && !AppModel.readsOnly }

    init(store: Store, settings: AppSettings) {
        self.store = store
        self.settings = settings
    }

    // MARK: What the owner does

    /// A task in the owner's own words. False when there was nothing in it or it could not be saved.
    @discardableResult
    func add(_ text: String) -> Bool {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return false }
        let row = Todo(id: UUID().uuidString, source: .added, text: text, at: now(), day: TaskDay.typed(text, on: now()))
        guard store.saveTodos([row]) else { return false }
        show()
        return true
    }

    /// Ticks it off, or takes the tick back. It moves between `open` and `done` at once.
    func setDone(_ isDone: Bool, _ item: TodoItem) {
        let date = now()
        change(item.ids) { $0.doneAt = isDone ? date : nil }
        // Where 4.0 and the notes of the meeting read it.
        let rows = rows(item.ids)
        for row in rows where row.meetingID != nil && !isShared(row) {
            // One tick a meeting: the one of the notes, when they have it. Taken back, both go.
            if isDone, row.source == .said, rows.contains(where: { $0.source == .notes && $0.meetingID == row.meetingID }) { continue }
            tick(row, isDone, date)
        }
    }

    /// It is nothing to do.
    func notTask(_ item: TodoItem) { leave(item, "Removed") { $0.answer = .notTask } }

    /// Somebody else's: it goes to their page when it is known whose it is.
    func notMine(_ item: TodoItem) {
        let before = rows(item.ids)
        leave(item, "Removed from your list") { $0.answer = .notMine }
        let mine = round
        Task {
            let owners = await finder.owners(of: before, input())
            guard !owners.isEmpty, mine == round else { return }
            store.saveTodos(rows(item.ids).map { row in
                var row = row
                (row.givenTo, row.givenVoice) = (owners[row.id]?.name, owners[row.id]?.voice)
                return row
            })
            if let name = Set(owners.values.map(\.name)).count == 1 ? owners.values.first?.name : nil { undo?.message = "Moved to \(name)" }
            show()
        }
    }

    /// Out of sight until that day.
    func putOff(_ item: TodoItem, until day: Date) {
        leave(item, "Hidden until \(TodoDay.words(TodoDay.key(day), now: now()))") { $0.later = TodoDay.key(day) }
    }

    /// Back in sight before its day.
    func showNow(_ item: TodoItem) {
        // Not nil: it was put off, so it goes to where it is seen and not back under Older.
        let today = TodoDay.key(now())
        change(item) { $0.later = today }
    }

    enum Later: CaseIterable, Identifiable {
        case tomorrow, nextWeek
        var id: Self { self }
        var title: String { self == .tomorrow ? "Tomorrow" : "Next Week" }
    }

    /// Next week is its Monday.
    func putOff(_ item: TodoItem, _ later: Later) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now())
        let day = later == .tomorrow ? calendar.date(byAdding: .day, value: 1, to: today)
            : calendar.nextDate(after: today, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)
        if let day { putOff(item, until: day) }
    }

    /// Yes to a maybe, also to an older one: it is in the list from now on.
    func keep(_ item: TodoItem) {
        change(item) {
            $0.isKept = true
            $0.isOld = nil
            $0.later = nil
        }
    }

    /// Taken back from somebody else's page.
    func isMine(_ item: TodoItem) {
        change(item) { ($0.answer, $0.givenTo, $0.givenVoice, $0.isKept, $0.isOld) = (nil, nil, nil, true, nil) }
    }

    /// Every older one leaves the list.
    func clearOlder() { leave(lists.older, "Cleared \(lists.older.count)") { $0.answer = .cleared } }

    /// No to every maybe.
    func clearMaybe() { leave(lists.maybe, "Removed \(lists.maybe.count)") { $0.answer = .notTask } }

    func takeBack() {
        guard let last = undo else { return }
        undo = nil
        round += 1
        let there = Set(store.todos.map(\.id))
        store.saveTodos(last.before.filter { there.contains($0.id) })
        show()
        onDecision(Set(last.before.compactMap(\.meetingID)))
    }

    private func leave(_ item: TodoItem, _ message: String, _ mutate: (inout Todo) -> Void) { leave([item], message, mutate) }

    private func leave(_ items: [TodoItem], _ message: String, _ mutate: (inout Todo) -> Void) {
        let ids = items.flatMap(\.ids)
        let before = rows(ids)
        guard !before.isEmpty, change(ids, mutate) else { return }
        round += 1
        let mine = round
        undo = Undo(message: message, before: before, round: mine)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Store.undoSeconds * 1e9))
            guard let self, self.undo?.round == mine else { return }
            self.undo = nil
        }
    }

    private func change(_ item: TodoItem, _ mutate: (inout Todo) -> Void) { change(item.ids, mutate) }

    @discardableResult
    private func change(_ ids: [String], _ mutate: (inout Todo) -> Void) -> Bool {
        let saved = store.saveTodos(rows(ids).map { row in
            var row = row
            mutate(&row)
            return row
        })
        show()
        if saved { onDecision(Set(rows(ids).compactMap(\.meetingID))) }
        return saved
    }

    private func rows(_ ids: [String]) -> [Todo] {
        let ids = Set(ids)
        return store.todos.filter { ids.contains($0.id) }
    }

    /// Two things said in one line: the tick of a line cannot tell which one is done.
    private func isShared(_ row: Todo) -> Bool {
        guard row.source == .said, let line = row.lines.last else { return false }
        return store.todos.contains { $0.id != row.id && $0.source == .said && $0.lines.last == line }
    }

    private func tick(_ row: Todo, _ isDone: Bool, _ date: Date) {
        guard let id = row.meetingID, let meeting = store.meeting(id) else { return }
        // Something said is ticked by its line, in the words of the line. When it was asked, that is the one with the yes.
        let line = row.source == .said ? row.lines.last : nil
        let text = line.flatMap { line in store.segments(of: id).first { $0.id == line }?.text } ?? row.text
        let old = meeting.details.done?.first { $0.line == line && ($0.text == text || (line == nil && $0.matches(text))) && (line != nil || $0.who == row.who || $0.speaker == row.speaker) }
        store.setDone(
            isDone,
            PersonPage.Task(
                id: row.id, text: text, who: row.who, origin: line == nil ? .notes : .words, date: row.at, title: "", meetingID: id,
                hit: line.map { SearchHit(item: "m:" + id, source: .meeting, line: $0, field: .spoken, date: row.at, title: "", speaker: nil, guess: nil, start: 0, score: 0, reach: .line, near: false) },
                done: old, speaker: row.speaker), at: date)
    }

    // MARK: Following the meetings

    /// Called by whatever shows the list, as often as it likes.
    func start() {
        guard watching.isEmpty else { return show() }
        // What the owner typed and threw away can no longer be taken back.
        if mayWrite() { store.deleteTodos(Set(store.todos.filter { $0.source == .added && [.notTask, .cleared].contains($0.answer) }.map(\.id))) }
        // On the next turn, when the change is made. A meeting that is being recorded has
        // no tasks yet: its lines come every few seconds and wake nobody.
        store.$meetings.map { _ in }.merge(with: store.$meetingSegments.map { _ in }, store.$meetingSides.map { _ in }, store.$terms.map { _ in }, settings.objectWillChange.map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.lookForChanges() } }
            .store(in: &watching)
        store.$todos.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { if let self, self.shown != self.store.todos { self.show() } } }.store(in: &watching)
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.show() } }.store(in: &watching)
        show()
        lookForChanges()
    }

    /// What the list is made from. Comparing it with an unchanged copy of itself costs next to nothing.
    private struct Source: Equatable {
        var meetings: [Meeting]
        var segments: [String: [MeetingSegment]]
        var sides: [String: MeetingSide]
        var terms: [VocabularyTerm]
        var own: String
        var isOn: Bool
    }
    private var source: Source?

    private func lookForChanges() {
        let live = Set(store.meetings.filter { !$0.status.isFinished }.map(\.id))
        let now = Source(
            meetings: live.isEmpty ? store.meetings : store.meetings.filter { !live.contains($0.id) }, segments: live.isEmpty ? store.meetingSegments : store.meetingSegments.filter { !live.contains($0.key) },
            sides: live.isEmpty ? store.meetingSides : store.meetingSides.filter { !live.contains($0.key) }, terms: store.terms, own: settings.meetingName, isOn: settings.isOn(.todoList))
        guard now != source else { return }
        source = now
        meetingsChanged()
    }

    /// How often the meetings were read, for the checks.
    private(set) var reads = 0

    private func meetingsChanged() {
        changes += 1
        guard running == nil else { return }
        running = Task { [weak self] in
            // A live meeting adds a line every few seconds, and none of them is a task before it is over.
            var wait: UInt64 = 50_000_000
            while let self, self.synced != self.changes {
                try? await Task.sleep(nanoseconds: wait)
                await self.sync()
                wait = 2_000_000_000
            }
            self?.running = nil
        }
    }

    private func input() -> TodoFinder.Input { store.taskInput(store.meetings.filter { !$0.unreadable && $0.status.isFinished }, own: settings.meetingName) }

    /// Reads the meetings and brings the saved rows up to date. Waits until
    /// that is done; used directly by the checks and the command.
    func sync() async {
        for _ in 0..<5 where !Task.isCancelled { if await read() { return } }
    }

    /// False when something changed in between.
    private func read() async -> Bool {
        guard settings.isOn(.todoList) else {
            synced = changes
            return true
        }
        reads += 1
        let (change, before, rows) = (changes, store.databasePath, store.todos)
        let input = input()
        let book = PeopleBook(terms: store.terms, ownName: settings.meetingName)
        let page = await store.index.page(book.owner, book)
        let found = await finder.find(page, input)
        let places = await finder.places(rows, found, input)
        let date = now()
        let start = store.todoStart
        // Comparing goes on beside the main thread, too.
        let merged = await Task.detached(priority: .utility) {
            let notes = Dictionary(input.meetings.map { ($0.id, $0.details.notes) }, uniquingKeysWith: { first, _ in first })
            return TodoSync.merged(found, rows, meetings: Set(input.meetings.map(\.id)), sides: input.sides, notes: { notes[$0] ?? nil }, start: start ?? date, places: places)
        }.value
        // Something changed meanwhile: what was read is not what is there.
        guard change == changes, before == store.databasePath, rows == store.todos else { return false }
        synced = change
        let isNew = !isReady || merged.hits != hits || !merged.changed.isEmpty || !merged.gone.isEmpty || unsaved != nil || shownOn != TodoDay.key(date)
        hits = merged.hits
        if mayWrite() {
            unsaved = nil
            if store.saveTodos(merged.changed) { for row in merged.ticked { tick(row, true, row.doneAt ?? date) } }
            store.deleteTodos(merged.gone)
            if start == nil { store.setTodoStart(date) }
        } else {
            let changed = Dictionary(merged.changed.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            let known = Set(store.todos.map(\.id))
            unsaved = store.todos.filter { !merged.gone.contains($0.id) }.map { changed[$0.id] ?? $0 } + merged.changed.filter { !known.contains($0.id) }
        }
        isReady = true
        if isNew { show() }
        // Everybody else's after that: the first time it goes through every meeting.
        let doubted = await finder.doubts(input)
        if !knowsDoubts || doubted != doubts { (doubts, knowsDoubts) = (doubted, true) }
        return true
    }

    /// Whether a task of the notes is only a maybe, on every page the same as on Home. Until the
    /// meetings have been read once nothing is called certain.
    func isMaybe(_ row: String, in meetingID: String) -> Bool {
        guard settings.isOn(.todoList) else { return false }
        guard knowsDoubts else { return true }
        let row = row.trimmingCharacters(in: .whitespaces)
        return doubts[meetingID]?.contains(row) == true && !store.isKept(row.firstIndex(of: ":").map { row[row.index(after: $0)...].trimmingCharacters(in: .whitespaces) } ?? row, meetingID)
    }

    /// The same for a task on somebody's page, which has lost the name in front.
    func isMaybe(_ task: PersonPage.Task) -> Bool {
        guard settings.isOn(.todoList), task.origin == .notes else { return false }
        guard knowsDoubts else { return true }
        return !store.isKept(task.text, task.meetingID) && doubts[task.meetingID]?.contains { row in row.firstIndex(of: ":").map { row[row.index(after: $0)...].trimmingCharacters(in: .whitespaces) == task.text } ?? false } == true
    }

    /// For the search index, which knows a row by its text.
    /// The first pass over every meeting is only waited for when nothing is known yet.
    func doubtsNow() async -> [String: Set<String>] {
        guard settings.isOn(.todoList) else { return [:] }
        let all = knowsDoubts ? doubts : await finder.doubts(input())
        return Dictionary(uniqueKeysWithValues: all.map { id, rows in
            (id, rows.filter { row in !store.isKept(row.firstIndex(of: ":").map { row[row.index(after: $0)...].trimmingCharacters(in: .whitespaces) } ?? row, id) })
        })
    }

    /// The rows as they would be, when nothing may be written.
    private var unsaved: [Todo]?

    private func show() {
        let titles = Dictionary(store.meetings.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let fresh = TodoLists(unsaved ?? store.todos, now: now(), title: { titles[$0] }, hit: { self.hits[$0] })
        (shown, shownOn) = (store.todos, TodoDay.key(now()))
        if fresh != lists { lists = fresh }
    }

    /// The rows the lists were made from, so that a change that is on screen already is not worked out again.
    private var shown: [Todo]?
    private var shownOn = ""

    // MARK: Other people

    /// What the owner said is somebody else's.
    func given(to person: PersonRef) -> [TodoItem] {
        guard store.todos.contains(where: { $0.answer == .notMine && $0.givenTo != nil }) else { return [] }
        let book = PeopleBook(terms: store.terms, ownName: settings.meetingName)
        let titles = Dictionary(store.meetings.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return store.todos.filter { row in row.answer == .notMine && row.givenTo.flatMap(book.person)?.id == person.id }
            .map { TodoItem([$0], title: { titles[$0] }, hit: { self.hits[$0] }) }
    }
}

extension Store {
    /// What tasks are judged on.
    func taskInput(_ meetings: [Meeting], own: String) -> TodoFinder.Input {
        TodoFinder.Input(
            meetings: meetings, segments: meetingSegments, sides: meetingSides, terms: terms, own: own,
            known: Dictionary(todos.compactMap { row in row.basis.map { ($0, (isMaybe: row.isMaybe, lines: row.lines)) } }, uniquingKeysWith: { first, _ in first }))
    }

    /// The owner said yes to this task of the notes on Home.
    func isKept(_ text: String, _ meetingID: String) -> Bool {
        todos.contains { $0.isKept == true && $0.source == .notes && $0.meetingID == meetingID && $0.text == text }
    }
}
