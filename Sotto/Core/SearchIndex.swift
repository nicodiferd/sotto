import Combine
import Foundation

/// Search over everything Sotto keeps. The index is built in the background at
/// launch and lives in memory only: guarantee 5 rules out readable text on
/// disk, and nothing here ever writes any.
///
/// It keeps itself current by comparing what the Store holds now with what it
/// held last. Any change to the Store's lists reaches it, whichever function
/// made the change, so new kinds of edits need no wiring here.
final class SearchIndex: ObservableObject, @unchecked Sendable {
    /// Everything searchable, as the Store holds it. Copies share storage, so
    /// taking one costs next to nothing.
    struct Snapshot {
        var items: [Dictation] = []
        var terms: [VocabularyTerm] = []
        var meetings: [Meeting] = []
        var segments: [String: [MeetingSegment]] = [:]
        var notes: [QuickNote] = []
        /// Only what the owner added: the others are lines of a meeting, and found there.
        var todos: [Todo] = []

        /// What people sound like has no place in an index. Names stay.
        var withoutVoices: Snapshot {
            var copy = self
            for index in copy.meetings.indices where copy.meetings[index].details.heard != nil || copy.meetings[index].details.voices != nil {
                copy.meetings[index].details.heard = nil
                copy.meetings[index].details.voices = nil
            }
            for index in copy.terms.indices where copy.terms[index].knowsVoice {
                copy.terms[index].voice = nil
                copy.terms[index].voiceCount = nil
                copy.terms[index].profile = nil
            }
            return copy
        }

        var holdsVoices: Bool {
            terms.contains(where: \.knowsVoice) || meetings.contains { !$0.voiceKeys.isEmpty }
        }
    }

    /// Goes up when the index has taken in a change. Open searches run again.
    @MainActor @Published private(set) var revision = 0
    /// False until everything saved has been read in once.
    @MainActor @Published private(set) var isReady = false

    private let queue = DispatchQueue(label: "app.sotto.search", qos: .userInitiated)
    private let lock = NSLock()
    /// The newest state not taken in yet. Guarded by `lock`.
    private var pending: Snapshot?
    // Only touched on `queue`.
    private let core = SearchCore()
    private var known = Snapshot()

    // MARK: Staying current

    /// Called by the Store after every change. Returns at once. A search asked
    /// for after this call always sees the change.
    func update(_ snapshot: Snapshot) {
        lock.lock()
        let waiting = pending != nil
        pending = snapshot
        lock.unlock()
        // One pass takes in every change made until it runs.
        if !waiting { queue.async { self.takeIn() } }
    }

    private func takeIn() {
        lock.lock()
        let next = pending
        pending = nil
        lock.unlock()
        guard let next = next?.withoutVoices else { return }
        let before = core.revision
        apply(next)
        let changed = core.revision != before
        lock.lock()
        let more = pending != nil
        lock.unlock()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if changed { self.revision += 1 }
                // Loading fills the lists one by one; ready means all of them.
                if !more, !self.isReady { self.isReady = true }
            }
        }
    }

    private func apply(_ next: Snapshot) {
        // Comparing a list with an unchanged copy of itself is instant.
        if next.items != known.items { syncDictations(next.items) }
        if next.terms != known.terms { syncTerms(next.terms) }
        syncMeetings(next)
        if next.notes != known.notes { syncNotes(next.notes) }
        if next.todos != known.todos { syncTodos(next.todos) }
        known = next
    }

    private func syncDictations(_ items: [Dictation]) {
        var old = Dictionary(known.items.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for item in items {
            let before = old.removeValue(forKey: item.id)
            if let before, before.rawText == item.rawText, before.cleanText == item.cleanText, before.replacedText == item.replacedText,
                before.targetApp == item.targetApp, before.createdAt == item.createdAt
            {
                continue
            }
            core.upsert(Self.source(item))
        }
        core.remove(old.keys.map { "d:" + $0 })
    }

    private func syncNotes(_ notes: [QuickNote]) {
        var old = Dictionary(known.notes.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for note in notes where old.removeValue(forKey: note.id) != note { core.upsert(Self.source(note)) }
        core.remove(old.keys.map { "q:" + $0 })
    }

    private func syncTodos(_ todos: [Todo]) {
        var old = Dictionary(known.todos.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for todo in todos where old.removeValue(forKey: todo.id)?.text != todo.text { core.upsert(Self.source(todo)) }
        core.remove(old.keys.map { "o:" + $0 })
    }

    private func syncTerms(_ terms: [VocabularyTerm]) {
        var old = Dictionary(known.terms.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for term in terms where old.removeValue(forKey: term.id) != term { core.upsert(Self.source(term)) }
        core.remove(old.keys.map { "t:" + $0 })
        core.setSpellings(terms.map { [$0.text] + $0.aliases })
    }

    private func syncMeetings(_ next: Snapshot) {
        var old = Dictionary(known.meetings.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for meeting in next.meetings {
            let before = old.removeValue(forKey: meeting.id)
            let segments = next.segments[meeting.id] ?? []
            if let before, before.details == meeting.details, before.createdAt == meeting.createdAt,
                segments == known.segments[meeting.id] ?? []
            {
                continue
            }
            core.upsert(Self.source(meeting, segments))
        }
        if !old.isEmpty { core.remove(old.keys.map { "m:" + $0 }) }
    }

    // MARK: What is searchable

    static func source(_ item: Dictation) -> SearchItem {
        var lines: [SearchItem.Line] = []
        if !item.deliveredText.isEmpty {
            lines.append(.init(id: "text", field: .text, text: item.deliveredText, speaker: MeetingSegment.me))
        }
        if item.cleanText != nil, !item.rawText.isEmpty {
            lines.append(.init(id: "original", field: .original, text: item.rawText, speaker: MeetingSegment.me))
        }
        // What an edit by voice replaced is found like the rest: no text is only in the place it was taken from.
        if let replaced = item.replacedText, !replaced.isEmpty {
            lines.append(.init(id: "replaced", field: .original, text: replaced, speaker: MeetingSegment.me))
        }
        return SearchItem(
            key: "d:" + item.id, source: .dictation, date: item.createdAt, title: item.targetApp ?? "", lines: lines,
            speakers: [MeetingSegment.me: SearchItem.me], context: item.targetApp ?? "")
    }

    static func source(_ meeting: Meeting, _ segments: [MeetingSegment]) -> SearchItem {
        let spoken = meeting.marked(segments).spoken
        let people = meeting.details.people
        // Voices named without being listed as on the call: found, but shown where they are.
        var voices: [String] = []
        for (_, name) in meeting.details.speakerNames.sorted(by: { $0.key < $1.key })
        where !name.isEmpty && !people.contains(name) && !voices.contains(name) { voices.append(name) }

        var lines: [SearchItem.Line] = []
        if !meeting.unreadable { lines.append(.init(id: "title", field: .title, text: meeting.title)) }
        if !people.isEmpty { lines.append(.init(id: "people", field: .people, text: people.joined(separator: ", "))) }
        if !voices.isEmpty { lines.append(.init(id: "voices", field: .people, text: voices.joined(separator: ", "))) }
        for (index, line) in MeetingNotes.lines(meeting.details.notes ?? "").enumerated() {
            lines.append(.init(id: "note:\(index)", field: .note, text: line.text))
        }
        var names: [String: String] = [:]
        var guesses: [String: String] = [:]
        for segment in spoken {
            lines.append(
                .init(id: segment.id, field: .spoken, text: segment.text, start: segment.start, speaker: segment.speaker))
            // Found by what was first heard too, but never a line of its own.
            if let original = meeting.details.heardAs?[segment.id] {
                lines.append(
                    .init(id: segment.id + SearchItem.firstHeard, field: .original, text: original, start: segment.start, speaker: segment.speaker))
            }
            if names[segment.speaker] == nil {
                names[segment.speaker] = meeting.name(for: segment.speaker)
                if case .suggested(let guess) = meeting.nameSource(for: segment.speaker), !Person(id: "", name: guess.name).isPlaceholder { guesses[segment.speaker] = guess.name }
            }
        }
        return SearchItem(
            key: "m:" + meeting.id, source: .meeting, date: meeting.createdAt, title: meeting.title, lines: lines,
            speakers: names, guesses: guesses, context: ([meeting.title] + people + voices).joined(separator: " "),
            with: (people + voices).joined(separator: ", "))
    }

    /// A quick note, one line for each of its paragraphs.
    static func source(_ note: QuickNote) -> SearchItem {
        let lines = note.paragraphs.enumerated().map {
            SearchItem.Line(id: "p\($0.offset)", field: .text, text: $0.element, speaker: MeetingSegment.me)
        }
        return SearchItem(
            key: "q:" + note.id, source: .quickNote, date: note.updatedAt, title: note.title, lines: lines,
            speakers: [MeetingSegment.me: SearchItem.me])
    }

    static func source(_ todo: Todo) -> SearchItem {
        SearchItem(
            key: "o:" + todo.id, source: .todo, date: todo.at, title: "To do", lines: [.init(id: "text", field: .text, text: todo.text, speaker: MeetingSegment.me)],
            speakers: [MeetingSegment.me: SearchItem.me])
    }

    static func source(_ term: VocabularyTerm) -> SearchItem {
        var lines = [SearchItem.Line(id: "entry", field: .entry, text: term.text)]
        if !term.aliases.isEmpty {
            lines.append(.init(id: "aliases", field: .aliases, text: term.aliases.joined(separator: ", ")))
        }
        if !term.note.isEmpty { lines.append(.init(id: "note", field: .about, text: term.note)) }
        if !term.pack.isEmpty { lines.append(.init(id: "pack", field: .about, text: term.pack)) }
        return SearchItem(
            key: "t:" + term.id, source: .entry, date: term.createdAt, title: term.text, lines: lines,
            context: term.kind.title, with: term.kind.title)
    }

    // MARK: Searching

    /// Runs off the main thread. Changes made to the Store before this call are
    /// taken in first. Returns nil when the task was cancelled while waiting,
    /// so a fast typist never queues up work nobody will see.
    func search(_ text: String, filter: SearchFilter = SearchFilter(), limit: Int = 200) async -> SearchResults? {
        let cancelled = Flag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !cancelled.isSet else { return continuation.resume(returning: nil) }
                    self.takeIn()
                    var results = self.core.search(SearchQuery(text), filter: filter, limit: limit)
                    results.typed = text
                    continuation.resume(returning: results)
                }
            }
        } onCancel: {
            cancelled.set()
        }
    }

    /// The same, waiting for the answer. For commands and checks, not for screens.
    func searchNow(_ text: String, filter: SearchFilter = SearchFilter(), limit: Int = 200) -> SearchResults {
        inspect { $0.search(SearchQuery(text), filter: filter, limit: limit) }
    }

    /// Everyone who can be picked in the "said by" filter.
    func people() async -> [Person] {
        await withCheckedContinuation { continuation in
            queue.async {
                self.takeIn()
                continuation.resume(returning: self.core.people().map { Person(id: $0.key, name: $0.name) })
            }
        }
    }

    /// Which of these words are anywhere in the index.
    func known(_ words: [String]) async -> Set<String> {
        await withCheckedContinuation { continuation in
            queue.async {
                self.takeIn()
                continuation.resume(returning: Set(words.filter(self.core.knows)))
            }
        }
    }

    /// The lines a question is answered from. `doubts` are tasks of the notes that are only a maybe, by meeting.
    func evidence(for question: MeetingQuestion, base: SearchFilter, doubts: [String: Set<String>] = [:]) async -> AskEvidence {
        await withCheckedContinuation { continuation in
            queue.async {
                self.takeIn()
                continuation.resume(returning: AskEvidence.find(question, in: self.core, base: base, doubts: doubts))
            }
        }
    }

    /// The page of one person.
    func page(_ person: PersonRef, _ book: PeopleBook) async -> PersonPage {
        await withCheckedContinuation { continuation in
            queue.async {
                self.takeIn()
                continuation.resume(returning: PersonPage.build(person, book, meetings: self.known.meetings, core: self.core))
            }
        }
    }

    /// The same, waiting for it. For checks, not for screens.
    func pageNow(_ person: PersonRef, _ book: PeopleBook) -> PersonPage {
        inspect { PersonPage.build(person, book, meetings: known.meetings, core: $0) }
    }

    /// The same lines as they are now, by id. Lines that are gone or say
    /// something else are left out. One that was cut where the speaker changes
    /// comes back as its pieces.
    func current(_ hits: [SearchHit]) async -> [String: [SearchHit]] {
        await withCheckedContinuation { continuation in
            queue.async {
                self.takeIn()
                var found: [String: [SearchHit]] = [:]
                for (item, wanted) in Dictionary(grouping: hits, by: \.item) {
                    let lines = self.core.lines(of: item).map(\.hit)
                    let places = Dictionary(lines.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                    for hit in wanted {
                        guard let at = places[hit.id] else { continue }
                        if lines[at].text == hit.text {
                            found[hit.id] = [lines[at]]
                        } else if hit.field == .spoken {
                            found[hit.id] = Self.pieces(of: hit.text, in: lines[at...])
                        }
                    }
                }
                continuation.resume(returning: found)
            }
        }
    }

    /// The lines from the first on that together say exactly this. Lines by
    /// others in between, said at the same time, are passed over.
    private static func pieces(of text: String, in lines: ArraySlice<SearchHit>) -> [SearchHit]? {
        var rest = text.split(whereSeparator: \.isWhitespace)[...]
        var pieces: [SearchHit] = []
        for line in lines.prefix(40) where line.field == .spoken {
            let words = line.text.split(whereSeparator: \.isWhitespace)
            guard !words.isEmpty, rest.starts(with: words) else { continue }
            pieces.append(line)
            rest = rest.dropFirst(words.count)
            if rest.isEmpty { return pieces }
        }
        return nil
    }

    struct Person: Identifiable, Hashable {
        /// The name without case and accents, which is what the filter compares.
        var id: String
        var name: String

        /// "Speaker 2" is a different voice in every meeting, so it is no one to filter by.
        /// Whoever said a line that is only maybe somebody's.
        static let someone = "Someone"

        var isPlaceholder: Bool {
            name == Self.someone || name == "Them" || name == "Others" || (name.hasPrefix("Speaker ") && name.dropFirst(8).allSatisfy(\.isNumber))
        }
    }

    /// Whether anything in here says what somebody sounds like. For the self test.
    var holdsVoices: Bool { inspect { _ in known.holdsVoices } }

    /// Runs on the index itself, with every change taken in. Used by the self test.
    func inspect<T>(_ work: (SearchCore) -> T) -> T {
        queue.sync {
            takeIn()
            return work(core)
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}

extension MeetingNotes.Line {
    var text: String {
        switch self {
        case .heading(let text), .bullet(let text), .text(let text): return text
        }
    }
}

extension Store {
    /// Called whenever one of the lists changes, whatever changed it.
    func refreshIndex() {
        index.update(.init(items: items, terms: terms, meetings: meetings, segments: meetingSegments, notes: quickNoteList,
            todos: todos.filter { $0.source == .added && $0.answer == nil }))
    }
}
