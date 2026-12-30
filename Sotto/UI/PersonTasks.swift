import SwiftUI

/// What is to do, on the page of a person. On the owner's page it is the whole
/// list, with every way out and a field to add one. On another's it is what the
/// notes list under their name and what the owner gave to them.
struct PersonTasks: View {
    @EnvironmentObject private var todos: TodoList
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: Store

    let page: PersonPage
    let person: PersonRef
    @Binding var chosen: String?
    var opensAll = false
    @State private var text = ""
    @State private var showsMaybe = false
    @State private var showsOlder = false
    @State private var showsLater = false
    @FocusState private var typing: Bool

    /// Certain and open, for the tab.
    static func openCount(_ page: PersonPage, _ todos: TodoList) -> Int {
        page.person.isMe ? todos.open.count : certain(page, todos).count + todos.given(to: page.person).filter { !$0.isDone }.count
    }

    /// The same test as on Home: what the notes list and nobody took on is a maybe here, too.
    private static func certain(_ page: PersonPage, _ todos: TodoList) -> [PersonPage.Task] { page.open.filter { $0.origin == .notes && !todos.isMaybe($0) } }
    private static func maybe(_ page: PersonPage, _ todos: TodoList) -> [PersonPage.Task] {
        page.open.filter { $0.origin == .notes && todos.isMaybe($0) } + page.open.filter { $0.origin == .words }
    }

    /// Everything the pane can show, in its order, with where it opens.
    static func rows(_ page: PersonPage, _ todos: TodoList) -> [(id: String, hit: SearchHit?)] {
        page.person.isMe ? (todos.open + todos.maybe + todos.older + todos.later + todos.done).map { ($0.id, $0.hit) }
            : (todos.given(to: page.person)).map { ($0.id, $0.hit) } + (certain(page, todos) + maybe(page, todos) + page.done).map { ($0.id, $0.hit) }
    }

    var body: some View {
        if person.isMe { own } else { theirs }
    }

    // MARK: The owner's

    private var own: some View {
        VStack(spacing: 0) {
            TodoField(text: $text, typing: $typing)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            Divider()
            if !todos.isReady {
                Color.clear
            } else if todos.lists == TodoLists() {
                ContentUnavailableView("Nothing to do", systemImage: "checklist", description: Text("Tasks from meeting notes appear here."))
                    .frame(maxHeight: .infinity)
            } else {
                List(selection: $chosen) {
                    if todos.open.isEmpty { Text(todos.maybe.isEmpty && todos.older.isEmpty ? "Nothing to do." : "Nothing certain to do.").foregroundStyle(.secondary).selectionDisabled() }
                    ForEach(todos.open) { TodoRow(item: $0).tag($0.id) }
                    if !todos.maybe.isEmpty {
                        fold("Maybe (\(todos.maybe.count))", $showsMaybe)
                        if showsMaybe { ForEach(todos.maybe) { TodoRow(item: $0).tag($0.id) } }
                    }
                    if !todos.older.isEmpty {
                        fold("Older (\(todos.older.count))", $showsOlder) {
                            // Only beside what can be seen.
                            if showsOlder { Button("Clear Older") { todos.clearOlder() }.buttonStyle(.wordLink).font(.callout) }
                        }
                        if showsOlder { ForEach(todos.older) { TodoRow(item: $0).tag($0.id) } }
                    }
                    if !todos.later.isEmpty {
                        fold("Later (\(todos.later.count))", $showsLater)
                        if showsLater { ForEach(todos.later) { TodoRow(item: $0).tag($0.id) } }
                    }
                    if !todos.done.isEmpty { Section("Done") { ForEach(todos.done) { TodoRow(item: $0).tag($0.id) } } }
                }
                .listStyle(.inset)
                .accessibilityLabel("To do")
            }
            TodoUndoBar()
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear {
            todos.start()
            if opensAll || (todos.open.isEmpty && !todos.maybe.isEmpty) { showsMaybe = true }
            if opensAll || (todos.open.isEmpty && todos.maybe.isEmpty) { showsOlder = true }
            if opensAll { showsLater = true }
            // Home's link "3 maybe" or "9 older" leads to what it names, not to a folded row.
            let navigation = DashboardWindow.shared.navigation
            if let fold = navigation.personFold {
                if fold == .maybe { showsMaybe = true } else { showsOlder = true }
                navigation.personFold = nil
            }
        }
    }

    private func fold(_ title: String, _ isOpen: Binding<Bool>, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 8) {
            FoldRow(title, isOpen: isOpen)
            action()
        }
        .padding(.vertical, 4)
        .selectionDisabled()
    }

    // MARK: Somebody else's

    @ViewBuilder private var theirs: some View {
        let given = todos.given(to: person)
        let (open, said, done) = (Self.certain(page, todos), Self.maybe(page, todos), page.done)
        if given.isEmpty, open.isEmpty, said.isEmpty, done.isEmpty {
            ContentUnavailableView("Nothing to do", systemImage: "checklist", description: Text("Tasks from meeting notes appear here."))
        } else {
            List(selection: $chosen) {
                if given.allSatisfy(\.isDone), open.isEmpty { Text("Nothing certain to do.").foregroundStyle(.secondary).selectionDisabled() }
                ForEach(given.filter { !$0.isDone }) { self.given($0) }
                ForEach(open) { row($0) }
                if !said.isEmpty {
                    fold("Maybe (\(said.count))", $showsMaybe)
                    if showsMaybe { ForEach(said) { row($0) } }
                }
                if !done.isEmpty || given.contains(where: \.isDone) {
                    Section("Done") {
                        ForEach(given.filter(\.isDone)) { self.given($0) }
                        ForEach(done) { row($0) }
                    }
                }
            }
            .listStyle(.inset)
            .accessibilityLabel("To do")
        }
    }

    /// One the owner said is theirs.
    private func given(_ item: TodoItem) -> some View {
        TickRow(
            text: item.text, isDone: item.isDone, detail: item.isDone ? "\(item.places.first?.title ?? ""), done \(Todo.shortDate(item.doneAt ?? item.date))" : item.origin(),
            day: item.isDone ? "" : item.dayWords(), isLate: item.isLate()
        ) { todos.setDone($0, item) }
        .contextMenu { Button("It Is Mine") { todos.isMine(item) } }
        .tag(item.id)
    }

    private func row(_ task: PersonPage.Task) -> some View {
        let text = TodoText.shown(task.text)
        let isDone = task.done != nil
        return TickRow(
            text: text, isDone: isDone, detail: "\(task.title), \(isDone ? "done \(Todo.shortDate(task.done!.at))" : Todo.shortDate(task.date))", day: "", isLate: false
        ) { store.setDone($0, task) }
        .tag(task.id)
    }
}

/// A box, what is to do and where it is from. The same on every page.
private struct TickRow: View {
    let text: String
    let isDone: Bool
    let detail: String
    let day: String
    let isLate: Bool
    let setDone: (Bool) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle(text, isOn: Binding(get: { isDone }, set: setDone))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help(isDone ? "Mark as open" : "Mark as done")
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(text).lineLimit(2).strikethrough(isDone).foregroundStyle(isDone ? .secondary : .primary).help(text)
                    Spacer(minLength: 0)
                    if !day.isEmpty { DayWords(day: day, isLate: isLate) }
                }
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}

/// "Thursday", or "5 days late" in the colour of a warning.
struct DayWords: View {
    let day: String
    let isLate: Bool

    var body: some View {
        Text(day)
            .font(isLate ? .caption.weight(.semibold) : .caption)
            .foregroundStyle(isLate ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(Theme.quiet))
            .fixedSize()
    }
}

/// One of the owner's own. What is only a maybe asks, and has no box to tick.
private struct TodoRow: View {
    @EnvironmentObject private var todos: TodoList
    let item: TodoItem

    var body: some View {
        Group {
            if item.isMaybe, !item.isDone, !item.isPutOff() {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.text).lineLimit(2).help(item.quote ?? item.text)
                        Text(item.origin()).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        Button("Add") { todos.keep(item) }.help("Add to the list")
                        Button("No") { todos.notTask(item) }.help("Not a task")
                    }
                    .fixedSize()
                }
                .padding(.vertical, 4)
            } else {
                TickRow(
                    text: item.text, isDone: item.isDone, detail: item.isDone && !item.isAdded ? "\(item.places[0].title), done \(Todo.shortDate(item.doneAt ?? item.date))" : item.origin(),
                    day: item.isDone ? "" : item.isPutOff() ? "Until \(TodoDay.words(item.later ?? ""))" : item.dayWords(), isLate: item.isLate() && !item.isPutOff()
                ) { todos.setDone($0, item) }
            }
        }
        .contextMenu { TodoMenu(item: item) }
    }
}

/// The ways out of the list, for a context menu or a menu button. No hint
/// where it goes: each says it itself, and can be taken back.
struct TodoMenu: View {
    @EnvironmentObject private var todos: TodoList
    let item: TodoItem

    var body: some View {
        Button(item.isDone ? "Mark as Open" : "Mark as Done") { todos.setDone(!item.isDone, item) }
        if !item.isDone {
            if item.isMaybe { Button("Add to the List") { todos.keep(item) } }
            if item.isPutOff() { Button("Show Now") { todos.showNow(item) } }
            Menu("Later") {
                ForEach(TodoList.Later.allCases) { later in Button(later.title) { todos.putOff(item, later) } }
            }
            Divider()
            if !item.isAdded { Button("Not Mine") { todos.notMine(item) } }
            Button("Not a Task") { todos.notTask(item) }
        }
    }
}

/// Type a task, or hold the dictation keys and say it. Return adds it.
struct TodoField: View {
    @EnvironmentObject private var todos: TodoList
    @Binding var text: String
    @FocusState.Binding var typing: Bool

    var body: some View {
        TextField("Add a task", text: $text)
            .textFieldStyle(.plain)
            .focused($typing)
            .onSubmit { if todos.add(text) { text = "" } }
            .onKeyPress(.escape) {
                guard !text.isEmpty else { return .ignored }
                text = ""
                return .handled
            }
            .accessibilityLabel("Add a task")
    }
}

/// "Removed" and Undo, for ten seconds after something left the list.
struct TodoUndoBar: View {
    @EnvironmentObject private var todos: TodoList

    var body: some View {
        if let undo = todos.undo {
            HStack(spacing: 8) {
                Text(undo.message)
                Spacer(minLength: 12)
                Button("Undo") { todos.takeBack() }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }
}

/// A task that was typed, found by search.
struct TodoDetail: View {
    @EnvironmentObject private var todos: TodoList
    let id: String

    var body: some View {
        VStack(spacing: 0) {
            // One that was joined with another has the id of the older of the two.
            if let item = (todos.open + todos.older + todos.later + todos.done).first(where: { $0.ids.contains(id) }) {
                TodoRow(item: item).padding(.horizontal, 20).padding(.vertical, 8)
            }
            Spacer(minLength: 0)
            TodoUndoBar()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { todos.start() }
    }
}
