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

/// One place to search everything: dictations, what was said in meetings, their
/// notes, titles and people, and the Directory.
struct SearchView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var index: SearchIndex
    @EnvironmentObject private var navigation: DashboardNavigation

    @State private var results = SearchResults()
    @State private var selection: String?
    @State private var people: [SearchIndex.Person] = []
    @FocusState private var typing: Bool

    private var text: String { navigation.searchText }
    private var filter: SearchFilter { navigation.searchFilter }
    private var hasWords: Bool { !SearchQuery(text).isEmpty }
    private var isAsking: Bool { hasWords || !filter.isEmpty }
    private var chosen: SearchHit? { results.hits.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if isAsking {
                HSplitView {
                    list
                        .frame(minWidth: 280, idealWidth: 340, maxWidth: 460, maxHeight: .infinity)
                    detail
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ContentUnavailableView(
                    "Search every word",
                    systemImage: "magnifyingglass",
                    description: Text(
                        "Type words in any order. Put them in quotation marks to find them together, exactly as said."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Search")
        .searches(text, filter, into: $results)
        .task(id: index.revision) { people = await index.people().filter { !$0.isPlaceholder } }
        .onAppear { typing = true }
        .onChange(of: navigation.searchRequests) { _, _ in typing = true }
        .onChange(of: results.hits.map(\.id)) { _, ids in
            // Keep the chosen result while typing narrows the list around it.
            if selection.map({ !ids.contains($0) }) ?? true { selection = ids.first }
        }
    }

    // MARK: Field and filters

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search everything you have said", text: $navigation.searchText)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($typing)
                    .accessibilityLabel("Search everything")
                    .accessibilityHint("Up and down arrows move through the results")
                    // The arrows walk the results while the field keeps the keyboard.
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.escape) {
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
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(typing ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.separator), lineWidth: 1))

            HStack(spacing: 12) {
                Picker("Show", selection: $navigation.searchKind) {
                    Text("All").tag(SearchFilter.Kind?.none)
                    ForEach(SearchFilter.Kind.allCases) { Text($0.title).tag(SearchFilter.Kind?.some($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Kind of result")
                Spacer(minLength: 0)
                Picker("Said by", selection: $navigation.searchPerson) {
                    Text("Anyone").tag(String?.none)
                    if !people.isEmpty { Divider() }
                    ForEach(people) { Text($0.name).tag(String?.some($0.id)) }
                    // Someone just renamed is still chosen until the list catches up.
                    if let person = navigation.searchPerson, !people.contains(where: { $0.id == person }) {
                        Text(person.capitalized).tag(String?.some(person))
                    }
                }
                .fixedSize()
                Picker("When", selection: $navigation.searchDates.when) {
                    ForEach(SearchDates.When.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("When it was said")
            }
            if navigation.searchDates.when == .between {
                HStack(spacing: 12) {
                    Spacer()
                    DatePicker("From", selection: $navigation.searchDates.from, in: ...navigation.searchDates.to, displayedComponents: .date)
                    DatePicker("To", selection: $navigation.searchDates.to, in: navigation.searchDates.from..., displayedComponents: .date)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func move(_ by: Int) -> KeyPress.Result {
        guard !results.hits.isEmpty else { return .ignored }
        let at = results.hits.firstIndex { $0.id == selection }
        selection = results.hits[min(max((at ?? -1) + by, 0), results.hits.count - 1)].id
        return .handled
    }

    // MARK: Results

    @ViewBuilder private var list: some View {
        if !index.isReady {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading your words").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if results.hits.isEmpty {
            if results.typed == text {
                ContentUnavailableView(
                    "No matches", systemImage: "magnifyingglass",
                    description: Text(
                        filter.isEmpty
                            ? "Nothing you have said or saved has these words."
                            : "Nothing has these words with the filters above."))
            } else {
                Color.clear
            }
        } else {
            let exact = results.hits.filter { !$0.near }
            let near = results.hits.filter(\.near)
            ScrollViewReader { proxy in
                List(selection: $selection) {
                    if !exact.isEmpty {
                        Section(count) { ForEach(exact) { ResultRow(hit: $0).tag($0.id) } }
                    }
                    if !near.isEmpty {
                        Section("Close spellings") { ForEach(near) { ResultRow(hit: $0).tag($0.id) } }
                    }
                }
                .listStyle(.inset)
                .accessibilityLabel("Results")
                .onChange(of: selection) { _, id in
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
        if let hit = chosen {
            FoundDetail(hit: hit, text: text, filter: filter) { selection = nil }
                .id(hit.item)
        } else {
            Color.clear
        }
    }
}

private struct ResultRow: View {
    let hit: SearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(who).fontWeight(.semibold)
                Spacer(minLength: 8)
                Text(hit.date, format: .dateTime.month(.abbreviated).day().year())
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .lineLimit(1)
            Text(hit.highlighted)
                .lineLimit(3)
            HStack(spacing: 6) {
                Text(place).lineLimit(1)
                Spacer(minLength: 8)
                if let remark = hit.remark { Badge(text: remark, color: .secondary) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch (hit.source, hit.field) {
        case (.dictation, _): return "text.quote"
        case (.entry, _): return "person.text.rectangle"
        case (.meeting, .note): return "note.text"
        case (.meeting, _): return "person.2.wave.2"
        }
    }

    private var who: String {
        switch hit.field {
        case .title: return "Meeting title"
        case .people: return "People on the call"
        case .note: return "Notes"
        case .entry, .aliases, .about: return hit.title
        default: return hit.speaker ?? SearchItem.me
        }
    }

    private var place: String {
        switch hit.source {
        case .dictation: return hit.title.isEmpty ? "Dictation" : "Dictation in \(hit.title)"
        case .meeting: return hit.field == .spoken ? "\(formatClock(hit.start)) in \(hit.title)" : hit.title
        case .entry: return hit.field == .aliases ? "Directory, misheard as" : "Directory"
        }
    }
}
