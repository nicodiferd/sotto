import Foundation

/// Everything the meetings hold about one person, worked out from the search
/// index when the page opens. Nothing here is saved.
struct PersonPage {
    enum Presence: Equatable {
        /// Their voice was heard, in this many lines.
        case heard(Int)
        /// A voice that may be theirs was heard.
        case maybe(Int, String)
        /// On the list of people, and not heard.
        case listed
        /// Invited in the calendar. Nobody checked whether they came.
        case invited
    }

    struct Visit: Identifiable {
        var id: String
        var title: String
        var date: Date
        var presence: Presence
        /// Where opening it goes: their first line, or the list of people.
        var hit: SearchHit
    }

    struct Task: Identifiable {
        enum Origin { case notes, words }
        var id: String
        var text: String
        /// The name it is listed under.
        var who: String
        var origin: Origin
        var date: Date
        var title: String
        var meetingID: String
        /// nil when the notes were rewritten and no longer have it.
        var hit: SearchHit?
        var done: DoneTask?
        /// Said by a voice that may be theirs.
        var isGuess = false
    }

    var person: PersonRef
    var visits: [Visit] = []
    var tasks: [Task] = []
    var about: [SearchHit] = []
    var saidCount = 0
    /// Others with the same first name.
    var namesakes: [PersonRef] = []
    /// What this person is called in some meetings, when it is not their name now.
    var otherNames: [String] = []
    /// Lines that only have a first name two people share are not on the page.
    var leavesOut: String?

    var heard: Int { visits.filter { if case .heard = $0.presence { return true } else { return false } }.count }
    var maybe: Int { visits.filter { if case .maybe = $0.presence { return true } else { return false } }.count }
    var notHeard: Int { visits.count - heard - maybe }
    var open: [Task] { tasks.filter { $0.done == nil } }
    var done: [Task] { tasks.filter { $0.done != nil } }

    /// Their own lines, newest meeting first, or the ones that match.
    static func said(_ text: String, by keys: Set<String>, in core: SearchCore, limit: Int = 1_000) -> SearchResults {
        core.search(SearchQuery(text), filter: SearchFilter(people: keys, includesGuesses: true, source: .meeting), limit: limit)
    }

    static func build(_ person: PersonRef, _ book: PeopleBook, meetings: [Meeting], core: SearchCore) -> PersonPage {
        var page = PersonPage(person: person)
        let keys = book.keys(of: person)
        let voices = core.voices()
        var called = Set<String>()
        var others: [String: PersonRef] = [:]

        for meeting in meetings where !meeting.unreadable {
            let key = "m:" + meeting.id
            let speakers = voices[key] ?? []
            let own = speakers.filter { keys.contains($0.key) }
            let guessed = speakers.filter { !keys.contains($0.key) && $0.guess.map { keys.contains(SearchText.nameKey($0)) } ?? false }
            let listed = meeting.details.people.first { keys.contains(SearchText.nameKey($0)) }
            for name in own.map(\.name) + [listed].compactMap({ $0 }) where SearchText.nameKey(name) != SearchText.nameKey(person.name) { called.insert(name) }
            for name in speakers.map(\.name) + meeting.details.people { others[name] = others[name] ?? book.person(named: name) }

            let lines = own.reduce(0) { $0 + $1.lines }
            let presence: Presence
            if lines > 0 {
                presence = .heard(lines)
            } else if let voice = guessed.max(by: { $0.lines < $1.lines }), voice.lines > 0 {
                presence = .maybe(voice.lines, voice.name)
            } else if listed != nil {
                let isAdded = meeting.details.addedPeople?.contains { keys.contains(SearchText.nameKey($0)) } ?? false
                presence = meeting.details.peopleFromCalendar == true && !isAdded ? .invited : .listed
            } else {
                continue
            }
            let first = (lines > 0 ? own : guessed).compactMap(\.first).min { $0.start < $1.start }
            let place = first.flatMap { core.hit(item: key, line: $0.line) } ?? core.hit(item: key, line: "people") ?? core.hit(item: key, line: "title")
            guard let place else { continue }
            page.visits.append(Visit(id: meeting.id, title: meeting.title, date: meeting.createdAt, presence: presence, hit: place))
        }
        page.visits.sort { ($0.date, $1.id) > ($1.date, $0.id) }
        page.otherNames = called.filter { !person.isMe || $0 != SearchItem.me }.sorted()

        // Two people called Dana: "Dana" alone could be either.
        for other in book.people { others[other.name] = other }
        let firstName = Self.first(person.name)
        page.namesakes = Set(others.values.filter { $0.id != person.id && Self.first($0.name) == firstName }).sorted { $0.name < $1.name }

        page.saidCount = said("", by: keys, in: core, limit: 0).total
        page.about = about(person, book, keys, &page, in: core)
        page.tasks = tasks(person, book, keys, meetings: meetings, voices: voices, core: core)
        return page
    }

    private static func first(_ name: String) -> String { SearchText.tokens(name).first?.text ?? "" }

    // MARK: What others said

    private static func about(
        _ person: PersonRef, _ book: PeopleBook, _ keys: Set<String>, _ page: inout PersonPage, in core: SearchCore
    ) -> [SearchHit] {
        var names = person.isMe ? [person.name].filter { $0 != SearchItem.me } : book.names(of: person)
        let parts = SearchText.tokens(person.name).filter { !$0.joined }.map(\.text)
        let spelled = person.name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? person.name
        if parts.count > 1 {
            // Only the full name is sure when somebody else has the same first name.
            if page.namesakes.isEmpty { names.append(spelled) } else { page.leavesOut = spelled }
        }
        var found: [String: SearchHit] = [:]
        for name in names {
            let query = SearchQuery("\"\(name.replacingOccurrences(of: "\"", with: ""))\" ")
            let isOrdinary = SearchText.tokens(name).filter { !$0.joined }.count == 1 && English.isOrdinary(SearchText.fold(name))
            for hit in core.search(query, filter: SearchFilter(source: .meeting), limit: 5_000).hits where !hit.near && hit.reach == .line {
                guard hit.field == .spoken || hit.field == .note, !AskEvidence.sections.contains(hit.text.lowercased()) else { continue }
                // Their own words are not what others say about them.
                if [hit.speaker, hit.guess].contains(where: { $0.map { keys.contains(SearchText.nameKey($0)) } ?? false }) { continue }
                // "Will" is a name, "will" is not.
                if isOrdinary, !query.highlights(in: hit.text).contains(where: { hit.text[$0.range].first?.isUppercase ?? false }) { continue }
                found[hit.id] = found[hit.id] ?? hit
            }
        }
        return found.values.sorted { a, b in
            if a.date != b.date { return a.date > b.date }
            if a.item != b.item { return a.item < b.item }
            return (a.field == .note ? 0 : 1, a.start, a.line.count, a.line) < (b.field == .note ? 0 : 1, b.start, b.line.count, b.line)
        }
    }

    // MARK: Action items

    /// Theirs only when the notes list it under their name, or when they say
    /// "I will" themselves.
    private static func tasks(
        _ person: PersonRef, _ book: PeopleBook, _ keys: Set<String>, meetings: [Meeting], voices: [String: [SearchCore.Voice]], core: SearchCore
    ) -> [Task] {
        var tasks: [Task] = []
        for meeting in meetings where !meeting.unreadable {
            let key = "m:" + meeting.id
            let everyone = Array(Set((voices[key] ?? []).map(\.name) + meeting.details.people))
            func isTheirs(_ name: String) -> Bool {
                let name = name.trimmingCharacters(in: .whitespaces)
                if keys.contains(SearchText.nameKey(name)) { return true }
                // "Dana: ..." in a meeting with one Dana in it.
                let parts = SearchText.tokens(name).filter { !$0.joined }
                guard parts.count == 1, !everyone.contains(where: { SearchText.nameKey($0) == parts[0].text }) else { return false }
                let same = everyone.filter { first($0) == parts[0].text }
                return same.count == 1 && keys.contains(SearchText.nameKey(same[0]))
            }

            var ticked = (meeting.details.done ?? []).filter { isTheirs($0.who) }
            func tick(_ text: String) -> DoneTask? {
                let at = ticked.firstIndex { $0.text == text } ?? ticked.firstIndex { $0.matches(text) }
                return at.map { ticked.remove(at: $0) }
            }
            let start = tasks.count
            var section = ""
            for (line, text) in core.notes(of: key) {
                if AskEvidence.sections.contains(text.lowercased()) { section = text.lowercased(); continue }
                guard section == "action items", let colon = text.firstIndex(of: ":"), text.distance(from: text.startIndex, to: colon) <= 60 else { continue }
                let who = Meeting.parsePeople(String(text[..<colon]))
                guard let name = who.first(where: isTheirs) else { continue }
                let task = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard !task.isEmpty else { continue }
                tasks.append(
                    Task(
                        id: "\(meeting.id)/\(line)", text: task, who: name, origin: .notes, date: meeting.createdAt, title: meeting.title,
                        meetingID: meeting.id, hit: core.hit(item: key, line: line), done: tick(task)))
            }
            // What the notes already list is not said twice.
            let listed = tasks[start...].map { DoneTask(text: $0.text, who: $0.who, at: $0.date) }
            for voice in voices[key] ?? [] {
                let isSure = keys.contains(voice.key)
                guard isSure || voice.guess.map({ keys.contains(SearchText.nameKey($0)) }) ?? false else { continue }
                for (line, text) in core.spoken(in: key, by: voice.name) where isPromise(text) && !listed.contains(where: { $0.matches(text) }) {
                    tasks.append(
                        Task(
                            id: "\(meeting.id)/\(line)", text: text, who: voice.name, origin: .words, date: meeting.createdAt, title: meeting.title,
                            meetingID: meeting.id, hit: core.hit(item: key, line: line), done: tick(text), isGuess: !isSure))
                }
            }
            // Ticked off, and gone from the notes since: still done.
            for (index, old) in ticked.enumerated() {
                tasks.append(
                    Task(
                        id: "\(meeting.id)/done/\(index)", text: old.text, who: old.who, origin: .notes, date: meeting.createdAt, title: meeting.title,
                        meetingID: meeting.id, hit: core.hit(item: key, line: "title"), done: old))
            }
        }
        return tasks.enumerated().sorted { ($0.element.date, $1.offset) > ($1.element.date, $0.offset) }.map(\.element)
    }

    private static let promise = try! NSRegularExpression(
        pattern: #"\b(i will|i'll|i\u2019ll|i promise|i am going to|i'm going to|i\u2019m going to|i can take (that|this|it)|let me (check|find|ask|send|look|write|call))\b(?!\s+(not|never|be|say|tell you|admit|have to go|see you|let you))"#,
        options: .caseInsensitive)

    /// "I will send it", but not "if I will" or "I will be late".
    static func isPromise(_ text: String) -> Bool {
        // Most lines have none of these words, and this is run on all of them.
        guard text.utf8.count >= 12, !text.hasSuffix("?") else { return false }
        return promise.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
