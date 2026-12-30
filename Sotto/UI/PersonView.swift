import SwiftUI

/// Everything the meetings hold about one person: when they were there, what
/// they said, what they took on, and what others said about them.
struct PersonView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var index: SearchIndex
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: DashboardNavigation
    @EnvironmentObject private var todos: TodoList

    let person: PersonRef

    enum Part: String, CaseIterable, Identifiable {
        case said, meetings, tasks, about
        var id: String { rawValue }
    }

    @State var part = Part.said
    /// Pictures show what is folded, too.
    var opensAll = false
    @State private var page: PersonPage?
    @State private var said = SearchResults()
    @State private var text = ""
    @State private var chosen: String?
    @State private var editing: VocabularyTerm?
    @FocusState private var typing: Bool
    /// The first load and the user's own changes show at once.
    @State private var isUrgent = true

    private var book: PeopleBook { PeopleBook(terms: store.terms, ownName: settings.meetingName) }
    private var term: VocabularyTerm? { person.termID.flatMap { id in store.terms.first { $0.id == id } } }
    /// The name as it is now: the page may be open while it is changed.
    private var name: String { term?.text ?? person.name }

    private struct Row: Identifiable {
        var id: String
        var hit: SearchHit
    }

    var body: some View {
        VStack(spacing: 0) {
            if let page {
                header(page)
                Divider()
                HSplitView {
                    list(page)
                        .frame(minWidth: 280, idealWidth: 340, maxWidth: 380, maxHeight: .infinity)
                    detail
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Color.clear
            }
        }
        .navigationTitle(person.isMe ? "You" : name)
        .task(id: Reload(revision: index.revision, own: settings.meetingName)) { await load() }
        .searches(text, SearchFilter(people: book.keys(of: person), includesGuesses: true, source: .meeting), limit: 1_000, into: $said)
        .onChange(of: part) { _, _ in chosen = nil; settle() }
        .onChange(of: said.revision) { _, _ in settle() }
        .onChange(of: said.typed) { _, _ in chosen = nil; settle() }
        .sheet(item: $editing) { TermEditor(term: $0) }
        .background { shortcuts }
    }

    private struct Reload: Hashable {
        var revision: Int
        var own: String
    }

    private func load() async {
        // A live meeting adds a line every few seconds. The page can wait a moment.
        if page != nil, !isUrgent {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
        }
        let found = await index.page(person, book)
        guard !Task.isCancelled else { return }
        if page == nil { start(found) }
        page = found
        isUrgent = false
        settle()
    }

    /// The tab the page opens on: the one asked for, else what is to do when there is something.
    private func start(_ page: PersonPage) {
        if let wanted = navigation.personPart {
            part = wanted
            navigation.personPart = nil
        } else if part == .said, openTasks(page) > 0 {
            part = .tasks
        }
    }

    /// Open tasks the notes list under this name.
    private func openTasks(_ page: PersonPage) -> Int {
        settings.isOn(.todoList) ? PersonTasks.openCount(page, todos) : page.open.filter { $0.origin == .notes }.count
    }

    /// Something that is listed is open.
    private func settle() {
        guard let page else { return }
        let rows = rows(page)
        if let chosen, rows.contains(where: { $0.id == chosen }) { return }
        // A task that was typed has no meeting to show.
        if part == .tasks, settings.isOn(.todoList), PersonTasks.rows(page, todos).contains(where: { $0.id == chosen }) { return }
        chosen = rows.first?.id
    }

    // MARK: Header

    private func header(_ page: PersonPage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.title2.weight(.semibold)).lineLimit(2).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                    Group {
                        Text(summary(page))
                        if let note = term?.note, !note.isEmpty { Text(note).lineLimit(2) }
                        if !page.otherNames.isEmpty {
                            Text("Called \(page.otherNames.formatted(.list(type: .and))) in some meetings").lineLimit(2)
                        }
                        if !page.namesakes.isEmpty { namesakes(page) }
                    }
                    .font(.callout)
                    .foregroundStyle(Theme.quiet)
                }
                Spacer(minLength: 12)
                if let term {
                    Button("Edit\u{2026}") { editing = term }.fixedSize()
                } else if !person.isMe {
                    Button("Add to Directory") {
                        store.saveTerms([
                            VocabularyTerm(text: person.name, source: .manual, fixCase: !English.isEveryday(person.name), kind: .person)
                        ])
                        // From now on this is the page of that entry.
                        if let last = navigation.pages.indices.last, let now = book.person(named: person.name) { navigation.pages[last] = now }
                    }
                    .fixedSize()
                    .help("Sotto then listens for the name and can learn the voice")
                }
            }
            HStack(spacing: 8) {
                Picker("Show", selection: $part) {
                    ForEach(Part.allCases) { Text(title($0, page)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("What to show")
                Spacer(minLength: 0)
                if part == .said {
                    TextField("Search what \(person.isMe ? "you" : "they") said", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 140, maxWidth: 260)
                        .focused($typing)
                        .onKeyPress(.downArrow) { move(1) }
                        .onKeyPress(.upArrow) { move(-1) }
                        .onKeyPress(.escape) {
                            guard !text.isEmpty else { return .ignored }
                            text = ""
                            return .handled
                        }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// Only what is to do carries a number: the one the owner acts on.
    private func title(_ part: Part, _ page: PersonPage) -> String {
        switch part {
        case .said: return "Said"
        case .meetings: return "Meetings"
        case .tasks: return openTasks(page) > 0 ? "To do (\(openTasks(page).formatted()))" : "To do"
        case .about: return "About"
        }
    }

    /// "In 5 meetings, spoke in 2, maybe in 1 more".
    private func summary(_ page: PersonPage) -> String {
        let all = page.visits.count
        guard all > 0 else { return "In no meetings yet" }
        var text = "In \(counted(all, "meeting"))"
        if page.heard < all { text += page.heard == 0 ? ", spoke in none" : ", spoke in \(page.heard.formatted())" }
        if page.maybe > 0 { text += ", maybe in \(page.maybe.formatted()) more" }
        return text
    }

    private func namesakes(_ page: PersonPage) -> some View {
        HStack(spacing: 8) {
            Text("Not the same as")
            ForEach(page.namesakes.prefix(4)) { other in
                Button(other.name) { navigation.open(other) }.buttonStyle(.wordLink)
            }
        }
    }

    // MARK: Lists

    private func rows(_ page: PersonPage) -> [Row] {
        switch part {
        case .said: return said.hits.map { Row(id: $0.id, hit: $0) }
        case .meetings: return page.visits.map { Row(id: $0.id, hit: $0.hit) }
        case .tasks where settings.isOn(.todoList): return PersonTasks.rows(page, todos).compactMap { row in row.hit.map { Row(id: row.id, hit: $0) } }
        case .tasks: return (page.open + page.done).compactMap { task in task.hit.map { Row(id: task.id, hit: $0) } }
        case .about: return page.about.map { Row(id: $0.id, hit: $0) }
        }
    }

    @ViewBuilder private func list(_ page: PersonPage) -> some View {
        if part == .tasks, settings.isOn(.todoList) {
            PersonTasks(page: page, person: person, chosen: $chosen, opensAll: opensAll)
        } else if rows(page).isEmpty, part != .said || said.typed == text {
            empty(page)
        } else {
            ScrollViewReader { proxy in
                List(selection: $chosen) {
                    switch part {
                    case .said:
                        Section(saidTitle) { ForEach(said.hits) { SaidRow(hit: $0).tag($0.id) } }
                    case .meetings:
                        ForEach(page.visits) { VisitRow(visit: $0).tag($0.id) }
                    case .tasks:
                        let (fromNotes, fromWords) = (page.open.filter { $0.origin == .notes }, page.open.filter { $0.origin == .words })
                        if !fromNotes.isEmpty { Section("From the notes") { tasks(fromNotes) } }
                        if !fromWords.isEmpty { Section(person.isMe ? "You said you would" : "Said they would") { tasks(fromWords) } }
                        if !page.done.isEmpty { Section("Done") { tasks(page.done) } }
                    case .about:
                        if let name = page.leavesOut {
                            Text("Lines that only say \u{201C}\(name)\u{201D} are left out: you know more than one.")
                                .font(.caption).foregroundStyle(.secondary).selectionDisabled()
                        } else if !page.namesakes.isEmpty {
                            Text("You know more than one \(name), so some of these may be about another.")
                                .font(.caption).foregroundStyle(.secondary).selectionDisabled()
                        }
                        ForEach(page.about) { ResultRow(hit: $0).tag($0.id) }
                    }
                }
                .listStyle(.inset)
                .accessibilityLabel(title(part, page))
                .onChange(of: chosen) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
    }

    private var saidTitle: String {
        if said.total > said.hits.count { return "\(text.isEmpty ? "Newest" : "Best") \(said.hits.count.formatted()) of \(said.total.formatted())" }
        return text.isEmpty ? "Newest first" : said.total == 1 ? "1 result" : "\(said.total.formatted()) results"
    }

    private func setDone(_ isDone: Bool, _ task: PersonPage.Task) {
        isUrgent = true
        store.setDone(isDone, task)
    }

    private func tasks(_ tasks: [PersonPage.Task]) -> some View {
        ForEach(tasks) { task in
            TaskRow(task: task) { setDone($0, task) }.tag(task.id)
        }
    }

    @ViewBuilder private func empty(_ page: PersonPage) -> some View {
        let who = person.isMe ? "You" : name
        switch part {
        case .said where !text.isEmpty:
            ContentUnavailableView("No matches", systemImage: "magnifyingglass", description: Text("\(who) did not say these words in a meeting."))
        case .said:
            ContentUnavailableView(
                "Nothing heard yet", systemImage: "waveform",
                description: Text(page.visits.isEmpty
                    ? "What \(person.isMe ? "you say" : "this person says") in meetings appears here."
                    : "\(who) \(person.isMe ? "were" : "was") listed, but no speaker has this name."))
        case .meetings:
            ContentUnavailableView("No meetings", systemImage: "person.2.wave.2", description: Text("Meetings with \(person.isMe ? "you" : name) appear here."))
        case .tasks:
            ContentUnavailableView("Nothing to do", systemImage: "checklist", description: Text("Tasks from meeting notes appear here."))
        case .about:
            ContentUnavailableView("Nobody mentioned \(person.isMe ? "you" : name)", systemImage: "text.bubble", description: Text("What others say about \(person.isMe ? "you" : "this person") appears here."))
        }
    }

    // MARK: The line that is open

    @ViewBuilder private var detail: some View {
        if let page, let hit = rows(page).first(where: { $0.id == chosen })?.hit {
            if part == .said, !text.isEmpty {
                FoundDetail(
                    source: .meeting, itemID: hit.itemID, hit: hit, text: text,
                    filter: SearchFilter(people: book.keys(of: person), includesGuesses: true, source: .meeting)) {}
                    .id(hit.item)
            } else {
                FoundDetail(source: .meeting, itemID: hit.itemID, hit: hit, cited: [hit.line]) {}
                    .id(hit.item)
            }
        } else {
            Color.clear
        }
    }

    private func move(_ by: Int) -> KeyPress.Result {
        guard let page else { return .ignored }
        let rows = rows(page)
        guard !rows.isEmpty else { return .ignored }
        let at = rows.firstIndex { $0.id == chosen }
        let next = min(max((at ?? -1) + by, 0), rows.count - 1)
        chosen = rows[next].id
        AccessibilityNotification.Announcement("\(next + 1) of \(rows.count). \(rows[next].hit.snippet)").post()
        return .handled
    }

    private var shortcuts: some View {
        ZStack {
            ForEach(Array(Part.allCases.enumerated()), id: \.element) { number, part in
                Button("Show \(part.rawValue)") { self.part = part }.keyboardShortcut(KeyEquivalent(Character("\(number + 1)")), modifiers: .command)
            }
            Button("Search on This Page") { part = .said; typing = true }.keyboardShortcut("f", modifiers: .command)
            Button("Mark as Done") {
                if part == .tasks, settings.isOn(.todoList), person.isMe {
                    if let item = (todos.open + todos.older + todos.done).first(where: { $0.id == chosen }) { todos.setDone(!item.isDone, item) }
                    return
                }
                guard part == .tasks, let task = page?.tasks.first(where: { $0.id == chosen }) else { return }
                setDone(task.done == nil, task)
            }
            .keyboardShortcut("d", modifiers: .command)
            Button("Back") { _ = navigation.pages.popLast() }.keyboardShortcut("[", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// A line they said. Who said it is clear from the page, so only a guess is named.
private struct SaidRow: View {
    let hit: SearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(hit.highlighted).lineLimit(3)
            HStack(spacing: 8) {
                Text("\(formatClock(hit.start)) in \(hit.title)").lineLimit(1)
                Spacer(minLength: 0)
                if let voice = hit.guess == nil ? nil : hit.speaker { Badge(text: "Maybe, \(voice)", color: .secondary) }
                if let remark = hit.remark { Badge(text: remark, color: .secondary) }
                Text(shortDate(hit.date)).fixedSize()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct VisitRow: View {
    let visit: PersonPage.Visit

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(visit.title).lineLimit(1)
                Spacer(minLength: 0)
                Text(shortDate(visit.date)).font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            Label(presence, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var presence: String {
        switch visit.presence {
        case .heard(let lines): return "Spoke, \(counted(lines, "line"))"
        case .maybe(let lines, let voice): return "Maybe \(voice), \(counted(lines, "line"))"
        case .listed: return "Listed, did not speak"
        case .invited: return "Invited, did not speak"
        }
    }

    private var symbol: String {
        switch visit.presence {
        case .heard: return "waveform"
        case .maybe: return "questionmark.circle"
        case .listed, .invited: return "person"
        }
    }
}

private struct TaskRow: View {
    let task: PersonPage.Task
    let setDone: (Bool) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle(isOn: Binding(get: { task.done != nil }, set: setDone)) { Text(task.done == nil ? "Mark as done" : "Mark as open") }
                .toggleStyle(.checkbox)
                .help(task.done == nil ? "Mark as done (\u{2318}D)" : "Mark as open (\u{2318}D)")
                .labelsHidden()
                .accessibilityLabel(task.text)
            VStack(alignment: .leading, spacing: 4) {
                Text(task.origin == .words ? "\u{201C}\(task.text)\u{201D}" : task.text)
                    .foregroundStyle(task.done == nil ? .primary : .secondary)
                    .lineLimit(4)
                HStack(spacing: 6) {
                    Text(task.title).lineLimit(1)
                    Spacer(minLength: 8)
                    if task.isGuess { Badge(text: "Maybe, \(task.who)", color: .secondary) }
                    if let done = task.done {
                        Text("Done \(done.at.formatted(.dateTime.month(.abbreviated).day()))")
                    } else {
                        Text(task.date, format: .dateTime.month(.abbreviated).day().year())
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
