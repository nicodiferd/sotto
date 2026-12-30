import SwiftUI

/// The time a search looks through. Kept as chosen, not as dates, so "Today"
/// is still today tomorrow.
struct SearchDates: Hashable {
    enum When: String, CaseIterable, Identifiable {
        case any, today, week, month, year, between
        var id: String { rawValue }

        var title: String {
            switch self {
            case .any: return "Any time"
            case .today: return "Today"
            case .week: return "Last 7 days"
            case .month: return "Last 30 days"
            case .year: return "Last 12 months"
            case .between: return "Between two dates"
            }
        }
    }

    var when = When.any
    var from = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    var to = Date()

    /// The end is not included.
    func range(now: Date = Date(), calendar: Calendar = .current) -> (from: Date?, to: Date?) {
        let today = calendar.startOfDay(for: now)
        switch when {
        case .any: return (nil, nil)
        case .today: return (today, nil)
        case .week: return (calendar.date(byAdding: .day, value: -6, to: today), nil)
        case .month: return (calendar.date(byAdding: .day, value: -29, to: today), nil)
        case .year: return (calendar.date(byAdding: .year, value: -1, to: today), nil)
        case .between:
            return (calendar.startOfDay(for: from), calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: to)))
        }
    }
}

/// Which result is open, and what happens to it when the results change.
struct SearchChoice {
    struct Question: Hashable {
        var text = ""
        var filter = SearchFilter()
    }

    private(set) var hit: SearchHit?
    /// Chosen by the user, not opened because it was first.
    private var picked = false
    private var position = 0
    private var asked = Question()
    private var order: [String] = []

    mutating func pick(_ hit: SearchHit) {
        self.hit = hit
        picked = true
        position = order.firstIndex(of: hit.id) ?? position
    }

    mutating func settle(_ results: SearchResults, asked question: Question, exists: (SearchHit) -> Bool) {
        let sameQuestion = question == asked
        asked = question
        order = results.hits.map(\.id)
        defer { position = hit.flatMap { hit in order.firstIndex(of: hit.id) } ?? position }
        guard let old = hit, sameQuestion || picked else { return first(results) }
        if let same = results.hits.first(where: { $0.id == old.id }) {
            hit = same
        } else if !sameQuestion {
            first(results)
        } else if let other = results.hits.first(where: { $0.item == old.item }) {
            // Edited: the same dictation or meeting, matched by another line.
            hit = other
        } else if !exists(old) {
            // Deleted: the one that took its place in the list.
            hit = results.hits.isEmpty ? nil : results.hits[min(position, results.hits.count - 1)]
        }
        // Edited so that it no longer matches: it stays open until something else is asked.
    }

    private mutating func first(_ results: SearchResults) {
        hit = results.hits.first
        picked = false
    }
}

/// One place to search everything: dictations, what was said in meetings, their
/// notes, titles and people, and the Directory.
struct SearchView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var index: SearchIndex
    @EnvironmentObject private var navigation: DashboardNavigation
    @EnvironmentObject private var asker: AskController

    @State private var results = SearchResults()
    @State private var people: [SearchIndex.Person] = []
    @FocusState private var typing: Bool

    private var text: String { navigation.searchText }
    private var filter: SearchFilter { navigation.searchFilter }
    private var hasWords: Bool { !SearchQuery(text).isEmpty }
    private var isLooking: Bool { hasWords || !filter.isEmpty }
    /// The answer, as long as its question and filters are still the ones shown.
    private var answer: AskAnswer? { asker.answer.flatMap { $0.question == text && $0.filter == filter ? $0 : nil } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if isLooking, answer == nil, index.isReady, results.hits.isEmpty, results.typed == text {
                // Nothing found: one message across the window, not half of it empty.
                noMatches
            } else if isLooking {
                HSplitView {
                    list
                        .frame(minWidth: 260, idealWidth: 340, maxWidth: 380, maxHeight: .infinity)
                    detail
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ContentUnavailableView(
                    "Search everything",
                    systemImage: "magnifyingglass",
                    description: Text("Use quotes for an exact phrase. Or ask a question about your meetings and press Return."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Search")
        .searches(text, filter, into: $results)
        .task(id: index.revision) {
            people = await index.people().filter { !$0.isPlaceholder }
            // Renamed or deleted: a filter for nobody would only hide things.
            if let person = navigation.searchPerson, index.isReady, !people.contains(where: { $0.id == person }) {
                navigation.searchPerson = nil
            }
        }
        .onChange(of: navigation.searchRequests, initial: true) { _, asked in
            guard asked != navigation.searchRequestsSeen else { return }
            navigation.searchRequestsSeen = asked
            typing = true
        }
        .background {
            Button("Open Page") { if let name = openHit?.personName { navigation.openPerson(named: name) } }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(openHit?.personName == nil)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onChange(of: text) { _, _ in stopIfLeft() }
        .onChange(of: filter) { _, _ in stopIfLeft() }
        .onChange(of: results.revision) { _, _ in settle() }
        .onChange(of: results.typed) { _, _ in settle() }
        .onChange(of: results.hits.map(\.id)) { _, _ in settle() }
    }

    // MARK: Field and filters

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search or ask", text: $navigation.searchText)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .focused($typing)
                    .accessibilityLabel("Search everything")
                    .accessibilityHint("Up and down arrows move through the results. Return asks your meetings.")
                    // The arrows walk the results while the field keeps the keyboard.
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")], phases: .down) { _ in
                        // Return also confirms a word in some input methods.
                        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
                        ask()
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        if answer?.isRunning == true {
                            asker.stop()
                            return .handled
                        }
                        if answer != nil {
                            // First back to the results, then an empty field.
                            asker.dismiss()
                            return .handled
                        }
                        guard !text.isEmpty else { return .ignored }
                        navigation.searchText = ""
                        return .handled
                    }
                if !text.isEmpty {
                    Button {
                        navigation.searchText = ""
                        typing = true
                    } label: {
                        Label("Clear Search", systemImage: "xmark.circle.fill")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                // Always there, so the field does not change its shape with the first letter.
                Button("Ask", action: ask)
                    .disabled(!hasWords || answer?.isRunning == true)
                    .help("Answer this from your meetings (Return)")
                    .accessibilityHint("Writes a short answer from your meetings, with the lines it rests on")
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous)
                    .strokeBorder(typing ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.separator), lineWidth: 1))

            // One layout at every width: the filters never make the window wider.
            kindFilter
            HStack(spacing: 8) {
                personFilter
                dateFilter
                if navigation.searchDates.when == .between {
                    DatePicker("From", selection: $navigation.searchDates.from, in: ...navigation.searchDates.to, displayedComponents: .date)
                        .labelsHidden()
                        .accessibilityLabel("From")
                    Text("to").foregroundStyle(Theme.quiet)
                    DatePicker("To", selection: $navigation.searchDates.to, in: navigation.searchDates.from..., displayedComponents: .date)
                        .labelsHidden()
                        .accessibilityLabel("To")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var kindFilter: some View {
        Picker("Show", selection: $navigation.searchKind) {
            Text("All").tag(SearchFilter.Kind?.none)
            ForEach(SearchFilter.Kind.allCases) { Text($0.title).tag(SearchFilter.Kind?.some($0)) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel("Kind of result")
    }

    private var personFilter: some View {
        Picker("Said by", selection: $navigation.searchPerson) {
            Text("Said by anyone").tag(String?.none)
            if !people.isEmpty { Divider() }
            ForEach(people) { Text($0.name).tag(String?.some($0.id)) }
            // Still listed until the people are loaded.
            if let person = navigation.searchPerson, !people.contains(where: { $0.id == person }) {
                Text(person.capitalized).tag(String?.some(person))
            }
        }
        .labelsHidden()
        // A menu is as wide as its longest name, and there are long names.
        .frame(width: 150, alignment: .leading)
        .accessibilityLabel("Said by")
    }

    private var dateFilter: some View {
        Picker("When", selection: $navigation.searchDates.when) {
            ForEach(SearchDates.When.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel("When it was said")
    }

    private var choice: SearchChoice { navigation.searchChoice }
    private var selection: Binding<String?> {
        Binding(
            get: { choice.hit?.id },
            set: { id in
                if let hit = results.hits.first(where: { $0.id == id }) { navigation.searchChoice.pick(hit) }
            })
    }

    private func settle() {
        navigation.searchChoice.settle(results, asked: .init(text: results.typed, filter: filter)) { hit in
            switch hit.source {
            case .dictation: return store.item(hit.itemID) != nil
            case .meeting: return store.meeting(hit.itemID) != nil
            case .entry: return store.terms.contains { $0.id == hit.itemID }
            case .quickNote: return store.quickNoteList.contains { $0.id == hit.itemID }
            case .todo: return store.todos.contains { $0.id == hit.itemID }
            }
        }
    }

    /// A question nobody can see the answer to any more should not keep the model busy.
    private func stopIfLeft() {
        if asker.answer?.isRunning == true, answer == nil { asker.stop() }
    }

    /// The result or source that is open.
    private var openHit: SearchHit? {
        answer.map { shown in shown.rows.first { $0.tag == asker.chosen }?.hit } ?? choice.hit
    }

    private func ask() {
        guard hasWords, answer?.isRunning != true else { return }
        asker.ask(text, filter: filter)
    }

    private func move(_ by: Int) -> KeyPress.Result {
        if let rows = answer?.rows {
            guard !rows.isEmpty else { return .ignored }
            let at = rows.firstIndex { $0.tag == asker.chosen }
            let next = min(max((at ?? -1) + by, 0), rows.count - 1)
            asker.chosen = rows[next].tag
            let hit = rows[next].hit
            AccessibilityNotification.Announcement("\(next + 1) of \(rows.count). \(hit.speaker ?? hit.title). \(hit.snippet)").post()
            return .handled
        }
        guard !results.hits.isEmpty else { return .ignored }
        let at = results.hits.firstIndex { $0.id == choice.hit?.id }
        let next = min(max((at ?? -1) + by, 0), results.hits.count - 1)
        let hit = results.hits[next]
        navigation.searchChoice.pick(hit)
        // The keyboard stays in the field, so VoiceOver is told what was reached.
        AccessibilityNotification.Announcement(
            "\(next + 1) of \(results.hits.count). \(hit.speaker ?? hit.title). \(hit.snippet)").post()
        return .handled
    }

    // MARK: Results

    private var noMatches: some View {
        ContentUnavailableView {
            Label("No matches", systemImage: "magnifyingglass")
        } description: {
            Text(
                filter.isEmpty
                    ? "Nothing has all of these words."
                    : "Nothing has all of these words with these filters.")
        } actions: {
            if hasWords { Button("Ask Your Meetings", action: ask) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var list: some View {
        if let answer {
            AnswerList(answer: answer, askAgain: ask)
        } else if !index.isReady {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading").foregroundStyle(Theme.quiet)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if results.hits.isEmpty {
            if results.typed == text { noMatches } else { Color.clear }
        } else {
            let exact = results.hits.filter { !$0.near }
            let near = results.hits.filter(\.near)
            ScrollViewReader { proxy in
                List(selection: selection) {
                    if !exact.isEmpty {
                        Section(count) { ForEach(exact) { ResultRow(hit: $0).tag($0.id) } }
                    }
                    if !near.isEmpty {
                        Section("Close spellings") { ForEach(near) { ResultRow(hit: $0).tag($0.id) } }
                    }
                }
                .listStyle(.inset)
                .accessibilityLabel("Results")
                .onChange(of: choice.hit?.id) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }

    private var count: String {
        let shown = results.hits.filter { !$0.near }.count
        if shown < results.exact { return "Best \(shown.formatted()) of \(results.exact.formatted())" }
        if !hasWords { return "Newest first" }
        return shown == 1 ? "1 result" : "\(shown.formatted()) results"
    }

    @ViewBuilder private var detail: some View {
        if let answer {
            if let hit = answer.rows.first(where: { $0.tag == asker.chosen })?.hit {
                let cited = answer.cited(in: hit.item)
                FoundDetail(
                    source: hit.source, itemID: hit.itemID, hit: hit,
                    cited: cited.contains(hit.line) ? cited : [hit.line]) {}
                    .id(hit.item)
            } else {
                Color.clear
            }
        } else if let hit = choice.hit {
            // The results decide what is shown next once the item is gone.
            FoundDetail(source: hit.source, itemID: hit.itemID, hit: hit, text: text, filter: filter) {}
                .id(hit.item)
        } else {
            Color.clear
        }
    }
}

/// A name in a result that opens the person's page. Other rows show it as text.
struct PersonName: View {
    @EnvironmentObject private var navigation: DashboardNavigation
    let hit: SearchHit
    let text: AttributedString

    var body: some View {
        if let name = hit.personName {
            Button { navigation.openPerson(named: name) } label: { Text(text) }
                .buttonStyle(.plain)
                .help("Open \(name)\u{2019}s page (\u{2318}I)")
                // Part of a row that reads as one: as a button it would take over
                // the row, and choosing a line would open the page instead.
                .accessibilityRepresentation { Text(text) }
        } else {
            Text(text)
        }
    }
}

private struct PageAction: ViewModifier {
    @EnvironmentObject private var navigation: DashboardNavigation
    let hit: SearchHit

    func body(content: Content) -> some View {
        if let name = hit.personName {
            content.accessibilityAction(named: name == "Me" ? "Open Your Page" : "Open \(name)\u{2019}s Page") { navigation.openPerson(named: name) }
        } else {
            content
        }
    }
}

extension View {
    /// The way to a speaker's page for a row that reads as one element.
    func opensPage(of hit: SearchHit) -> some View { modifier(PageAction(hit: hit)) }
}

extension SearchHit {
    /// Whose page this result leads to: whoever said it in a meeting.
    var personName: String? {
        guard source == .meeting, field == .spoken, let speaker, !SearchIndex.Person(id: "", name: speaker).isPlaceholder else { return nil }
        return speaker
    }
}

struct ResultRow: View {
    let hit: SearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                PersonName(hit: hit, text: who).fontWeight(.semibold)
                if let guess = hit.guess { Text("maybe \(guess)") }
                Spacer(minLength: 0)
                Text(shortDate(hit.date))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .font(.caption)
            .lineLimit(1)
            Text(hit.highlighted)
                .lineLimit(3)
            let with = hit.source == .meeting ? hit.highlightedWith : nil
            if place != nil || with != nil || hit.remark != nil {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let place { Text(place).lineLimit(1) }
                        if let with { Text(with).lineLimit(2) }
                    }
                    Spacer(minLength: 0)
                    if let remark = hit.remark { Badge(text: remark, color: .secondary) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .opensPage(of: hit)
    }

    private var symbol: String {
        switch (hit.source, hit.field) {
        case (.dictation, _): return "text.quote"
        case (.entry, _): return "person.text.rectangle"
        case (.quickNote, _): return "square.and.pencil"
        case (.todo, _): return "checklist"
        case (.meeting, .note): return "note.text"
        case (.meeting, _): return "person.2.wave.2"
        }
    }

    private var who: AttributedString {
        switch hit.field {
        case .title: return AttributedString("Meeting")
        case .people: return AttributedString("People on the call")
        case .note: return AttributedString("Notes")
        case .entry, .aliases, .about: return hit.highlightedTitle
        default: return hit.highlightedSpeaker
        }
    }

    /// Where it is from. Nothing for a title, which is the line above itself.
    private var place: AttributedString? {
        switch hit.source {
        case .dictation:
            return hit.title.isEmpty ? AttributedString("Dictation") : AttributedString("Dictation in ") + hit.highlightedTitle
        case .meeting:
            if hit.field == .title { return nil }
            return hit.field == .spoken || hit.field == .original
                ? AttributedString("\(formatClock(hit.start)) in ") + hit.highlightedTitle : hit.highlightedTitle
        case .entry:
            // A word that only names the kind of entry: "person".
            if let kind = hit.with { return AttributedString(kind, marking: hit.withHighlights) + AttributedString(" in the Directory") }
            return AttributedString(hit.field == .aliases ? "Directory, misheard as" : "Directory")
        case .quickNote:
            return AttributedString("Quick note")
        case .todo:
            return AttributedString("To do")
        }
    }
}
