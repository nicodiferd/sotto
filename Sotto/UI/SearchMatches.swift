import SwiftUI

// What every screen that shows search results shares: running the search,
// marking the words, and stepping through the matches inside one item.

// MARK: Running a search

private struct SearchKey: Hashable {
    var text: String
    var filter: SearchFilter
    var revision: Int
}

private struct Searches: ViewModifier {
    @EnvironmentObject private var index: SearchIndex
    let text: String
    let filter: SearchFilter
    let limit: Int
    @Binding var results: SearchResults

    func body(content: Content) -> some View {
        // A new letter cancels the search for the one before it, and a change
        // to what is stored runs the search again.
        content.task(id: SearchKey(text: text, filter: filter, revision: index.revision)) {
            if let found = await index.search(text, filter: filter, limit: limit), !Task.isCancelled { results = found }
        }
    }
}

extension View {
    /// Keeps `results` the answer to `text`, now and after every change.
    func searches(_ text: String, _ filter: SearchFilter, limit: Int = 200, into results: Binding<SearchResults>)
        -> some View
    {
        modifier(Searches(text: text, filter: filter, limit: limit, results: results))
    }
}

// MARK: Marking words

extension AttributedString {
    /// Matching words get a tinted background. Close spellings are underlined
    /// too, so the difference does not rest on color.
    init(_ text: String, marking highlights: [SearchHighlight]) {
        self.init(text)
        for highlight in highlights {
            guard let start = AttributedString.Index(highlight.range.lowerBound, within: self),
                let end = AttributedString.Index(highlight.range.upperBound, within: self)
            else { continue }
            self[start..<end].backgroundColor = Theme.match
            if highlight.near { self[start..<end].underlineStyle = .single }
        }
    }
}

extension SearchHit {
    var highlighted: AttributedString { AttributedString(snippet, marking: highlights) }
    var highlightedTitle: AttributedString { AttributedString(title, marking: titleHighlights) }
    var highlightedSpeaker: AttributedString { AttributedString(speaker ?? SearchItem.me, marking: speakerHighlights) }
    /// "With Chris, Dana", when a word was found there and nowhere else shown.
    var highlightedWith: AttributedString? {
        with.map { AttributedString("With ") + AttributedString($0, marking: withHighlights) }
    }

    /// Said next to a result that is not a plain match.
    var remark: String? {
        if near { return "Close spelling" }
        if reach == .spread {
            switch source {
            case .meeting: return "On nearby lines"
            case .dictation: return "In both versions"
            case .entry: return "Across the entry"
            case .quickNote, .todo: return "On nearby lines"
            }
        }
        if field == .original { return line == "replaced" ? "Replaced by an edit" : "As first heard" }
        if goesOn { return "Other words further on" }
        return nil
    }
}

// MARK: The match being shown

/// Which lines of an opened item match, and which one is being shown.
struct MatchFocus: Equatable {
    var query: SearchQuery
    var lines: Set<String>
    /// The line being shown, and for a long dictation which match in it.
    var line: String
    var part = 0
    /// Shows whole lines, as the source of an answer, not the words of a search.
    var isCited = false
    /// Changes on every step, so going to the same place again scrolls again.
    var step = 0

    static let space = "match"
    static func anchor(_ line: String, _ part: Int = 0) -> String { "match/\(line)/\(part)" }
    var anchor: String { Self.anchor(line, part) }

    struct Anchor: Hashable {
        var id: String
        /// How far down the text it is, from 0 to 1.
        var position: Double
    }

    /// Matches close enough to read together count as one stop.
    static func stops(in text: String, query: SearchQuery) -> [Range<String.Index>] {
        var stops: [Range<String.Index>] = []
        for range in query.highlights(in: text).map(\.range) {
            if let last = stops.last, text.distance(from: last.upperBound, to: range.lowerBound) < 120 {
                stops[stops.count - 1] = last.lowerBound..<range.upperBound
            } else {
                stops.append(range)
            }
        }
        return stops
    }

    func highlighted(_ text: String, line: String) -> AttributedString {
        guard lines.contains(line) else { return AttributedString(text) }
        var result = AttributedString(text, marking: query.highlights(in: text))
        // Without words to mark, the line itself is what was looked for.
        if isCited { result.backgroundColor = line == self.line ? Theme.match : Theme.matchLine }
        return result
    }

    func anchors(in text: String, line: String) -> [Anchor] {
        guard lines.contains(line) else { return [] }
        if isCited { return [Anchor(id: Self.anchor(line), position: 0)] }
        return Self.stops(in: text, query: query).enumerated().map { index, range in
            Anchor(id: Self.anchor(line, index), position: Self.position(range.lowerBound, in: text))
        }
    }

    /// A turn is several lines joined with spaces: only the matching ones are
    /// marked, and the one being shown has a tint of its own.
    func highlighted(_ turn: Meeting.Turn) -> AttributedString {
        let places = Self.places(turn).filter { lines.contains($0.line) }
        guard !places.isEmpty else { return AttributedString(turn.text) }
        let words = query.highlights(in: turn.text).filter { word in places.contains { $0.range.overlaps(word.range) } }
        var result = AttributedString(turn.text)
        if let shown = places.first(where: { $0.line == line })?.range,
            let start = AttributedString.Index(shown.lowerBound, within: result),
            let end = AttributedString.Index(shown.upperBound, within: result)
        {
            result[start..<end].backgroundColor = isCited ? Theme.match : Theme.matchLine
        }
        for word in words {
            guard let start = AttributedString.Index(word.range.lowerBound, within: result),
                let end = AttributedString.Index(word.range.upperBound, within: result)
            else { continue }
            result[start..<end].backgroundColor = Theme.match
            if word.near { result[start..<end].underlineStyle = .single }
        }
        return result
    }

    func anchors(in turn: Meeting.Turn) -> [Anchor] {
        Self.places(turn).filter { lines.contains($0.line) }.map {
            Anchor(id: Self.anchor($0.line), position: Self.position($0.range.lowerBound, in: turn.text))
        }
    }

    private static func places(_ turn: Meeting.Turn) -> [(line: String, range: Range<String.Index>)] {
        let text = turn.text
        var offset = 0
        return turn.lines.compactMap { segment in
            let length = segment.text.utf8.count
            defer { offset += length + 1 }
            guard length > 0, offset + length <= text.utf8.count else { return nil }
            let start = text.utf8.index(text.utf8.startIndex, offsetBy: offset)
            return (segment.id, start..<text.utf8.index(start, offsetBy: length))
        }
    }

    private static func position(_ index: String.Index, in text: String) -> Double {
        text.isEmpty ? 0 : Double(text.utf8.distance(from: text.startIndex, to: index)) / Double(text.utf8.count)
    }
}

extension View {
    /// Places to scroll to inside one long piece of text.
    func matchAnchors(_ anchors: [MatchFocus.Anchor]) -> some View {
        overlay {
            GeometryReader { proxy in
                // Not identified by `id`: the whole column would then answer to it.
                ForEach(Array(anchors.enumerated()), id: \.offset) { _, anchor in
                    VStack(spacing: 0) {
                        Color.clear.frame(height: max(0, proxy.size.height * anchor.position - 1))
                        Color.clear.frame(height: 18).matchAnchor(anchor.id)
                        Spacer(minLength: 0)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// An editable field cannot mark single words, so all of them get the tint:
    /// as wide as the words, not as the field. Set the font after this.
    func matchedField(_ line: String, _ match: MatchFocus?, words: String) -> some View {
        let isMatch = match?.lines.contains(line) ?? false
        return background(alignment: .topLeading) {
            if isMatch, !words.isEmpty {
                Text(words)
                    .lineLimit(2)
                    .foregroundStyle(.clear)
                    .padding(.horizontal, 4)
                    .background(Theme.match, in: RoundedRectangle(cornerRadius: Theme.markRadius, style: .continuous))
                    .padding(.horizontal, -4)
                    .accessibilityHidden(true)
            }
        }
        .matchAnchor(MatchFocus.anchor(line))
    }
}

/// A scroll view that goes to the match being shown.
struct MatchScroll<Content: View>: View {
    let match: MatchFocus?
    var turns: [Meeting.Turn] = []
    @ViewBuilder var content: Content

    /// Only going somewhere scrolls. New matches further down, as in a live
    /// meeting, leave the reader where they are.
    private struct Place: Hashable {
        var anchor: String
        var step: Int
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView { content }
                .coordinateSpace(name: MatchFocus.space)
                .background(GeometryReader { Color.clear.preference(key: MatchPlaces.self, value: [Self.viewport: $0.size.height]) })
                .onPreferenceChange(MatchPlaces.self) { places.now = $0 }
                .task(id: match.map { Place(anchor: $0.anchor, step: $0.step) }) {
                    guard let match else { return }
                    let turn = turns.first { $0.lines.contains { $0.id == match.line } }
                    // A view that just appeared has nothing to scroll yet, and how
                    // long that takes depends on the Mac. So: go there, look
                    // whether the line is in sight, and try again when it is not.
                    for wait in [40, 60, 120, 250, 500, 1_000] as [UInt64] {
                        try? await Task.sleep(nanoseconds: wait * 1_000_000)
                        guard !Task.isCancelled, !isInSight(match.anchor) || wait == 40 else { return }
                        // Lines far down a transcript do not exist until they are
                        // near the screen, so go to their turn first.
                        if let turn, places.now[match.anchor] == nil {
                            proxy.scrollTo(turn.id, anchor: .center)
                        } else {
                            proxy.scrollTo(match.anchor, anchor: .center)
                        }
                    }
                }
        }
    }

    private static var viewport: String { "viewport" }
    private final class Places { var now: [String: CGFloat] = [:] }
    /// Read when it is time to scroll. It must not redraw anything.
    @State private var places = Places()

    private func isInSight(_ anchor: String) -> Bool {
        guard let place = places.now[anchor], let height = places.now[Self.viewport] else { return false }
        return place >= 0 && place <= height
    }
}

/// How far down the visible part each match is, and how tall that part is.
private struct MatchPlaces: PreferenceKey {
    static var defaultValue: [String: CGFloat] { [:] }
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// A place `MatchScroll` can go to and see that it got there.
    func matchAnchor(_ id: String) -> some View {
        self.id(id).background(
            GeometryReader { Color.clear.preference(key: MatchPlaces.self, value: [id: $0.frame(in: .named(MatchFocus.space)).midY]) })
    }
}

// MARK: An opened result

/// A dictation, meeting or Directory entry, opened at the matching line with a
/// bar to step through its other matches. Without a hit it is the plain item:
/// one view for both, so an open sheet survives an edit that changes the match.
struct FoundDetail: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var index: SearchIndex

    let source: SearchItem.Source
    let itemID: String
    var hit: SearchHit?
    var text = ""
    var filter = SearchFilter()
    /// Lines to show as they are, for an answer's sources, instead of the
    /// matches of a search.
    var cited: [String] = []
    let onDelete: () -> Void

    private struct Stop: Equatable {
        var line: String
        var part = 0
    }

    /// What was opened: a different one goes to its line, a change to the
    /// index alone does not move the reader.
    private struct Request: Hashable {
        var hit: String?
        var text: String
        var filter: SearchFilter
        var cited: [String]
    }

    private struct Key: Hashable {
        var request: Request
        var revision: Int
    }

    @State private var stops: [Stop] = []
    @State private var current = 0
    @State private var step = 0
    @State private var query = SearchQuery()
    @State private var lines = Set<String>()
    /// What the current stop was chosen for.
    @State private var opened: Request?

    private var request: Request { Request(hit: hit?.id, text: text, filter: filter, cited: cited) }

    private var match: MatchFocus? {
        guard stops.indices.contains(current) else { return nil }
        return MatchFocus(query: query, lines: lines, line: stops[current].line, part: stops[current].part, isCited: !cited.isEmpty, step: step)
    }

    var body: some View {
        VStack(spacing: 0) {
            // One cited line needs no counter and nowhere to step to.
            if stops.count > 1 || (cited.isEmpty && !stops.isEmpty) { bar }
            content
        }
        .task(id: Key(request: request, revision: index.revision)) { await findStops() }
    }

    private var bar: some View {
        PaneBar {
            Text(place)
                .font(.callout.monospacedDigit())
                .foregroundStyle(Theme.quiet)
            Spacer(minLength: 12)
            // With one match there is nowhere to step to.
            if stops.count > 1 {
                ControlGroup {
                    Button { go(-1) } label: { Label("Previous Match", systemImage: "chevron.up") }
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                        .help("Previous match (\u{21E7}\u{2318}G)")
                    Button { go(1) } label: { Label("Next Match", systemImage: "chevron.down") }
                        .keyboardShortcut("g", modifiers: .command)
                        .help("Next match (\u{2318}G)")
                }
                .labelStyle(.iconOnly)
                .fixedSize()
            }
        }
    }

    private var place: String {
        if !cited.isEmpty { return stops.count == 1 ? "1 line" : "Line \(current + 1) of \(stops.count)" }
        return stops.count == 1 ? "1 match" : "\(current + 1) of \(stops.count)"
    }

    @ViewBuilder private var content: some View {
        switch source {
        case .dictation:
            if let item = store.item(itemID) {
                DictationDetail(item: item, match: match, onDelete: onDelete)
            }
        case .meeting:
            if let meeting = store.meeting(itemID) {
                if meeting.id == meetings.activeID {
                    LiveMeeting(meeting: meeting, match: match)
                } else {
                    MeetingDetail(meeting: meeting, match: match, onDelete: onDelete)
                }
            }
        case .entry:
            if let term = store.terms.first(where: { $0.id == itemID }) {
                EntryDetail(term: term, match: match)
            }
        case .quickNote:
            if let note = store.quickNoteList.first(where: { $0.id == itemID }) {
                QuickNoteDetail(note: note, match: match, onDelete: onDelete)
            }
        case .todo:
            TodoDetail(id: itemID)
        }
    }

    private func go(_ by: Int) {
        guard !stops.isEmpty else { return }
        current = (current + by + stops.count) % stops.count
        step += 1
        AccessibilityNotification.Announcement(place).post()
    }

    private func findStops() async {
        let request = request
        guard let hit else {
            stops = []
            lines = []
            opened = nil
            return
        }
        if !cited.isEmpty {
            query = SearchQuery()
            lines = Set(cited)
            // Another source of the same meeting, or new lines in it, leave the reader in place.
            let isSame = opened?.hit == hit.id
            let place = isSame && stops.indices.contains(current) ? stops[current].line : hit.line
            stops = cited.map { Stop(line: $0) }
            current = cited.firstIndex(of: place) ?? cited.firstIndex(of: hit.line) ?? 0
            if !isSame { step += 1 }
            opened = request
            return
        }
        var inside = filter
        inside.item = hit.item
        guard let found = await index.search(text, filter: inside, limit: 5_000), !Task.isCancelled else { return }
        // In reading order, not by rank.
        let ordered = found.hits.sorted { Self.place($0) < Self.place($1) }
        var next: [Stop] = []
        if hit.source == .dictation, let item = store.item(hit.itemID) {
            for (line, text) in [("text", item.deliveredText), ("original", item.cleanText == nil ? "" : item.rawText), ("replaced", item.replacedText ?? "")] {
                let parts = MatchFocus.stops(in: text, query: found.query).indices
                // The original repeats the corrected text: it only counts for words that are not in there.
                if line == "text" || next.isEmpty || hit.line == "original" || hit.line == line { next += parts.map { Stop(line: line, part: $0) } }
            }
            lines = ["text", "original", "replaced"]
        } else {
            next = ordered.map { Stop(line: $0.line) }
            lines = Set(found.hits.flatMap { [$0.line] + $0.nearby })
        }
        // Keep the reader's place when the words around it change.
        let place = opened == request && stops.indices.contains(current) ? stops[current] : Stop(line: hit.line)
        query = found.query
        stops = next
        current = next.firstIndex(of: place) ?? next.firstIndex { $0.line == place.line } ?? 0
        if opened != request { step += 1 }
        opened = request
    }

    private static func place(_ hit: SearchHit) -> (Int, Double, Int) {
        switch hit.field {
        case .title: return (0, 0, 0)
        case .people: return (1, 0, hit.line == "voices" ? 1 : 0)
        case .note: return (2, 0, Int(hit.line.dropFirst(5)) ?? 0)
        default: return (3, hit.start, 0)
        }
    }
}

/// A Directory entry as a search result: everything about it, and a way to change it.
/// A quick note as a search result: its text with the words found, and what can be done with it.
struct QuickNoteDetail: View {
    @EnvironmentObject private var store: Store
    let note: QuickNote
    var match: MatchFocus?
    var onDelete: () -> Void = {}
    @State private var confirmDelete = false

    var body: some View {
        MatchScroll(match: match) {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(MeetingsView.dayAndTime(note.updatedAt))
                            .font(.title2.weight(.semibold))
                        Text("Quick note, \(counted(note.text.wordCount, "word"))")
                            .font(.callout)
                            .foregroundStyle(Theme.quiet)
                    }
                    Spacer(minLength: 12)
                    CopyButton(what: "this note") { note.text }
                    MoreMenu("this note") {
                        Button("Copy for AI") { OutputService.copy(QuickNoteBook.forAI(note)) }
                        Divider()
                        Button("Delete\u{2026}", role: .destructive) { confirmDelete = true }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(note.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                            Text(match?.highlighted(paragraph, line: "p\(index)") ?? AttributedString(paragraph))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("p\(index)")
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: Theme.pageWidth + 40, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Delete this note?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                store.deleteQuickNote(note.id)
                onDelete()
            }
        } message: {
            Text("Removed from this Mac. Older backups still hold it.")
        }
    }
}

private struct EntryDetail: View {
    @EnvironmentObject private var navigation: DashboardNavigation
    let term: VocabularyTerm
    let match: MatchFocus?
    @State private var editing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(match?.highlighted(term.text, line: "entry") ?? AttributedString(term.text))
                        .font(.title2.weight(.semibold))
                        .textSelection(.enabled)
                    Text(term.enabled ? "\(term.kind.title) in your Directory" : "\(term.kind.title) in your Directory, turned off")
                        .font(.callout)
                        .foregroundStyle(Theme.quiet)
                }
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        row("Note", term.note, line: "note")
                        row("Misheard as", term.aliases.joined(separator: ", "), line: "aliases")
                        row("Word pack", term.pack, line: "pack")
                        row("From", term.source.title, line: "")
                    }
                }
                HStack(spacing: 8) {
                    if term.kind == .person { Button("Open Page") { navigation.openPerson(named: term.text) } }
                    Button("Edit\u{2026}") { editing = true }
                }
            }
            .padding(20)
            .frame(maxWidth: Theme.pageWidth + 40, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $editing) { TermEditor(term: term) }
    }

    @ViewBuilder private func row(_ name: String, _ text: String, line: String) -> some View {
        if !text.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(name).foregroundStyle(Theme.quiet).frame(width: 90, alignment: .leading)
                Text(match?.highlighted(text, line: line) ?? AttributedString(text))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
