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
        guard let next else { return }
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
        known = next
    }

    private func syncDictations(_ items: [Dictation]) {
        var old = Dictionary(known.items.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for item in items {
            let before = old.removeValue(forKey: item.id)
            if let before, before.rawText == item.rawText, before.cleanText == item.cleanText,
                before.targetApp == item.targetApp, before.createdAt == item.createdAt
            {
                continue
            }
            core.upsert(Self.source(item))
        }
        core.remove(old.keys.map { "d:" + $0 })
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
        return SearchItem(
            key: "d:" + item.id, source: .dictation, date: item.createdAt, title: item.targetApp ?? "", lines: lines,
            speakers: [MeetingSegment.me: SearchItem.me], context: item.targetApp ?? "")
    }

    static func source(_ meeting: Meeting, _ segments: [MeetingSegment]) -> SearchItem {
        let spoken = segments.spoken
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
        for segment in spoken {
            lines.append(
                .init(id: segment.id, field: .spoken, text: segment.text, start: segment.start, speaker: segment.speaker))
            if names[segment.speaker] == nil { names[segment.speaker] = meeting.name(for: segment.speaker) }
        }
        return SearchItem(
            key: "m:" + meeting.id, source: .meeting, date: meeting.createdAt, title: meeting.title, lines: lines,
            speakers: names, context: ([meeting.title] + people + voices).joined(separator: " "),
            with: (people + voices).joined(separator: ", "))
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

    /// The lines a question is answered from.
    func evidence(for question: MeetingQuestion, base: SearchFilter) async -> AskEvidence {
        await withCheckedContinuation { continuation in
            queue.async {
                self.takeIn()
                continuation.resume(returning: AskEvidence.find(question, in: self.core, base: base))
            }
        }
    }

    /// The same lines as they are now, by id. Lines that are gone are left out.
    func current(_ hits: [SearchHit]) async -> [String: SearchHit] {
        await withCheckedContinuation { continuation in
            queue.async {
                self.takeIn()
                var found: [String: SearchHit] = [:]
                for item in Set(hits.map(\.item)) { for line in self.core.lines(of: item) { found[line.hit.id] = line.hit } }
                continuation.resume(returning: found)
            }
        }
    }

    struct Person: Identifiable, Hashable {
        /// The name without case and accents, which is what the filter compares.
        var id: String
        var name: String

        /// "Speaker 2" is a different voice in every meeting, so it is no one to filter by.
        var isPlaceholder: Bool {
            ["Them", "Others"].contains(name) || name.range(of: #"^Speaker \d+$"#, options: .regularExpression) != nil
        }
    }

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
        index.update(.init(items: items, terms: terms, meetings: meetings, segments: meetingSegments))
    }
}
