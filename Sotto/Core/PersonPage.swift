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
        /// The voice it belongs to, as the meeting calls it.
        var speaker: String?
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
        let isFull = SearchText.tokens(person.name).filter { !$0.joined }.count > 1
        let spelled = person.name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? person.name
        if isFull {
            // Only the full name is sure when somebody else has the same first name.
            if page.namesakes.isEmpty {
                names.append(spelled)
            } else {
                page.leavesOut = spelled
                names.removeAll { SearchText.nameKey($0) == SearchText.nameKey(spelled) }
            }
        }
        // "Dana Smith" is not about somebody who is only called Dana.
        let others = page.namesakes.map(\.name).filter { SearchText.tokens($0).filter { !$0.joined }.count > 1 }
        var found: [String: SearchHit] = [:]
        for name in names {
            let query = SearchQuery("\"\(name.replacingOccurrences(of: "\"", with: ""))\" ")
            for hit in core.search(query, filter: SearchFilter(source: .meeting), limit: 5_000).hits where !hit.near && hit.reach == .line {
                guard hit.field == .spoken || hit.field == .note, !AskEvidence.sections.contains(hit.text.lowercased()) else { continue }
                // Their own words are not what others say about them.
                if [hit.speaker, hit.guess].contains(where: { $0.map { keys.contains(SearchText.nameKey($0)) } ?? false }) { continue }
                if mentions(name, in: hit.text, except: others) { found[hit.id] = found[hit.id] ?? hit }
            }
        }
        return found.values.sorted { a, b in
            if a.date != b.date { return a.date > b.date }
            if a.item != b.item { return a.item < b.item }
            return (a.field == .note ? 0 : 1, a.start, a.line.count, a.line) < (b.field == .note ? 0 : 1, b.start, b.line.count, b.line)
        }
    }

    /// Whether a text names somebody. "Will" at the start of a sentence is no
    /// name, and "Dana" in "Dana Smith" is somebody else.
    static func mentions(_ name: String, in text: String, except others: [String] = []) -> Bool {
        let tokens = SearchText.tokens(text).filter { !$0.joined }
        let words = tokens.map(\.text)
        func places(_ name: String) -> [Range<Int>] {
            let parts = SearchText.tokens(name).filter { !$0.joined }.map(\.text)
            guard !parts.isEmpty, words.count >= parts.count else { return [] }
            return (0...(words.count - parts.count)).filter { words[$0..<$0 + parts.count].elementsEqual(parts) }.map { $0..<$0 + parts.count }
        }
        let taken = others.filter { SearchText.nameKey($0) != SearchText.nameKey(name) }.flatMap(places)
        let utf8 = Array(text.utf8)
        return places(name).contains { place in
            if taken.contains(where: { $0.overlaps(place) }) { return false }
            guard place.count == 1, English.isOrdinary(words[place.lowerBound]) else { return true }
            let start = tokens[place.lowerBound].start
            guard String(decoding: utf8[start..<tokens[place.lowerBound].end], as: UTF8.self).first?.isUppercase ?? false else { return false }
            let before = String(decoding: utf8[..<start], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            return before.last.map { !".?!:\u{201C}\"".contains($0) } ?? false
        }
    }

    // MARK: Action items

    /// The same few names come up in every meeting. Each is looked up once.
    private final class Names {
        private let book: PeopleBook
        private var people: [String: PersonRef?] = [:]
        private var keys: [String: String] = [:]
        private var firsts: [String: String] = [:]
        var owner: PersonRef { book.owner }

        init(_ book: PeopleBook) { self.book = book }

        func person(named name: String) -> PersonRef? {
            if let known = people[name] { return known }
            let found = book.person(named: name)
            people[name] = .some(found)
            return found
        }
        func key(_ name: String) -> String {
            if let known = keys[name] { return known }
            keys[name] = SearchText.nameKey(name)
            return keys[name]!
        }
        func first(_ name: String) -> String {
            if let known = firsts[name] { return known }
            firsts[name] = PersonPage.first(name)
            return firsts[name]!
        }
    }

    /// Everyone in one meeting, to tell who a name in its notes means.
    private struct Room {
        private var people: [(ref: PersonRef, names: [String])] = []
        private let book: Names

        init(_ meeting: Meeting, _ voices: [SearchCore.Voice], _ book: Names) {
            self.book = book
            // The user is in every meeting, by their real name too.
            people = [(book.owner, [SearchItem.me, book.owner.name])]
            for name in voices.map(\.name) + meeting.details.people {
                guard let ref = book.person(named: name) else { continue }
                if let at = people.firstIndex(where: { $0.ref.id == ref.id }) { people[at].names.append(name) } else { people.append((ref, [name, ref.name])) }
            }
        }

        /// A bare first name is whoever here has it, and nobody when two do.
        func person(_ name: String) -> PersonRef? {
            let key = book.key(name)
            let same = people.filter { $0.names.contains { book.key($0) == key } }
            if same.count == 1 { return same[0].ref }
            // One word: its key is the word itself.
            if book.first(name) == key {
                let named = people.filter { $0.names.contains { book.first($0) == key } }
                if !named.isEmpty { return named.count == 1 ? named[0].ref : nil }
            }
            return book.person(named: name)
        }
    }

    /// "Dana and Marek", "Dana & Marek", "Dana (with Marek)".
    static func owners(_ text: String) -> [String] {
        var text = text
        for mark in ["&", "/", "+", "(with", "(", ")", " with "] { text = text.replacingOccurrences(of: mark, with: ",") }
        return Meeting.parsePeople(text)
    }

    /// Theirs only when the notes list it under their name, or when they say
    /// "I will" themselves. Ticks are given out for the whole meeting first,
    /// so one never lands on a task of somebody else.
    private static func tasks(
        _ person: PersonRef, _ book: PeopleBook, _ keys: Set<String>, meetings: [Meeting], voices: [String: [SearchCore.Voice]], core: SearchCore
    ) -> [Task] {
        let names = Names(book)
        var tasks: [Task] = []
        /// Every word of their names, to pass over meetings that have nothing of theirs.
        let own = Set((book.names(of: person) + (person.isMe ? [SearchItem.me, book.owner.name] : [])).flatMap { SearchText.tokens($0).map(\.text) })
        for meeting in meetings where !meeting.unreadable {
            let key = "m:" + meeting.id
            let speakers = voices[key] ?? []
            let done = meeting.details.done ?? []
            let isHere = speakers.contains { keys.contains($0.key) || $0.guess.map { keys.contains(SearchText.nameKey($0)) } ?? false }
            let notes = core.notes(of: key)
            guard isHere || !done.isEmpty || notes.contains(where: { note in
                note.text.firstIndex(of: ":").map { end in SearchText.tokens(String(note.text[..<end])).contains { own.contains($0.text) } } ?? false
            }) else { continue }
            let room = Room(meeting, speakers, names)
            func isTheirs(_ name: String) -> Bool { room.person(name)?.id == person.id }
            /// The one voice of whoever a name in the notes means.
            func voice(of name: String) -> String? {
                guard let who = room.person(name) else { return speakers.first { $0.name == name && $0.lines > 0 }?.speaker }
                let same = speakers.filter { $0.lines > 0 && names.person(named: $0.name)?.id == who.id }
                return same.count == 1 ? same[0].speaker : nil
            }

            // Everyone's, because a tick has to find its own among all of them.
            var all: [(task: Task, owners: [String])] = []
            var section = ""
            for (line, text) in notes {
                if AskEvidence.sections.contains(text.lowercased()) { section = text.lowercased(); continue }
                guard section == "action items", let colon = text.firstIndex(of: ":"), text.distance(from: text.startIndex, to: colon) <= 60 else { continue }
                let owners = owners(String(text[..<colon]))
                let what = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard !owners.isEmpty, !what.isEmpty else { continue }
                let who = owners.first(where: isTheirs) ?? owners[0]
                all.append(
                    (Task(
                        id: "\(meeting.id)/\(line)", text: what, who: who, origin: .notes, date: meeting.createdAt,
                        title: meeting.title, meetingID: meeting.id, hit: core.hit(item: key, line: line), speaker: voice(of: who)), owners))
            }
            let listed = all
            if isHere || !done.isEmpty {
                // Two voices can have the same name. Their lines come together.
                var heard = Set<String>()
                // A line that is only maybe theirs is no promise of theirs.
                for voice in speakers where !voice.speaker.hasSuffix(MeetingSegment.maybe) && heard.insert(voice.name).inserted && (done.isEmpty ? keys.contains(voice.key) || voice.guess.map({ keys.contains(SearchText.nameKey($0)) }) ?? false : true) {
                    let id = names.person(named: voice.name)?.id
                    for (line, text) in core.spoken(in: key, by: voice.name) where isPromise(text) {
                        // What the notes already list for them is not said twice.
                        if listed.contains(where: { note in
                            id != nil && note.owners.contains { room.person($0)?.id == id } && DoneTask(text: note.task.text, who: "", at: .distantPast).matches(text)
                        }) { continue }
                        all.append(
                            (Task(
                                id: "\(meeting.id)/\(line)", text: text, who: voice.name, origin: .words, date: meeting.createdAt, title: meeting.title,
                                meetingID: meeting.id, hit: core.hit(item: key, line: line), isGuess: !keys.contains(voice.key), speaker: voice.speaker), [voice.name]))
                    }
                }
            }

            var left = done
            /// Whoever has the voice a tick was made for. nil when that voice says nothing here any more.
            func holder(_ tick: DoneTask) -> Set<String>? {
                guard let speaker = tick.speaker, let voice = speakers.first(where: { $0.speaker == speaker && $0.lines > 0 }) else { return nil }
                return room.person(voice.name).map { [$0.id] }
            }
            func named(_ tick: DoneTask) -> Set<String> { Set(owners(tick.who).compactMap { room.person($0)?.id }) }
            let holders = Dictionary(all.map { ($0.task.id, Set($0.owners.compactMap { room.person($0)?.id })) }, uniquingKeysWith: { first, _ in first })
            func isVoice(_ tick: DoneTask, _ task: Task) -> Bool { !(holder(tick) ?? []).isDisjoint(with: holders[task.id] ?? []) }
            /// The notes may not have caught up with a corrected name yet.
            func isName(_ tick: DoneTask, _ task: Task) -> Bool { !named(tick).isDisjoint(with: holders[task.id] ?? []) }
            func give(_ fits: (DoneTask, Task) -> Bool, onlyOne: Bool = false) {
                for index in all.indices where all[index].task.done == nil {
                    let ticks = left.indices.filter { fits(left[$0], all[index].task) }
                    guard let tick = ticks.first else { continue }
                    if onlyOne {
                        let others = all.filter { $0.task.done == nil && fits(left[tick], $0.task) }
                        guard ticks.count == 1, others.count == 1 else { continue }
                    }
                    all[index].task.done = left.remove(at: tick)
                }
            }
            give { $0.line != nil && $0.line == $1.hit?.line && $0.text == $1.text }
            // A line that was cut where the speaker changes: the tick goes with
            // every promise that was in it, whoever turned out to say it.
            for tick in left where tick.line != nil {
                let whole = Self.plain(tick.text)
                let pieces = all.indices.filter { index in
                    let piece = Self.plain(all[index].task.text)
                    return all[index].task.origin == .words && all[index].task.done == nil && piece.count >= 3 && piece.count < whole.count
                        && (0...(whole.count - piece.count)).contains { whole[$0..<$0 + piece.count].elementsEqual(piece) }
                }
                guard !pieces.isEmpty else { continue }
                for index in pieces { all[index].task.done = tick }
                left.removeAll { $0 == tick }
            }
            give { $0.text == $1.text && isVoice($0, $1) }
            give { $0.text == $1.text && isName($0, $1) }
            give({ $0.matches($1.text) && isVoice($0, $1) }, onlyOne: true)
            give({ $0.matches($1.text) && isName($0, $1) }, onlyOne: true)

            for (task, owners) in all {
                if task.origin == .notes {
                    if owners.contains(where: isTheirs) { tasks.append(task) }
                } else if let voice = speakers.first(where: { $0.name == task.who }),
                    keys.contains(voice.key) || voice.guess.map({ keys.contains(SearchText.nameKey($0)) }) ?? false {
                    tasks.append(task)
                }
            }
            // Ticked off, and gone from the notes since: still done, and on the
            // page of whoever that voice belongs to now.
            for (index, old) in left.enumerated() {
                guard (holder(old) ?? named(old)).contains(person.id) else { continue }
                tasks.append(
                    Task(
                        id: "\(meeting.id)/done/\(index)", text: old.text, who: old.who, origin: .notes, date: meeting.createdAt, title: meeting.title,
                        meetingID: meeting.id, hit: core.hit(item: key, line: "title"), done: old))
            }
        }
        return tasks.enumerated().sorted { ($0.element.date, $1.offset) > ($1.element.date, $0.offset) }.map(\.element)
    }

    private static let promise = try! NSRegularExpression(
        pattern: #"\b(i will|i'll|i\u2019ll|i promise|i am going to|i'm going to|i\u2019m going to|i can take (that|this|it)|let me (check|find|ask|send|look|write|call))\b(?!\s+(\w+\s+)?(not|never|be|say|tell you|admit|have to go|see|have lunch|let you|pass on)\b)"#,
        options: .caseInsensitive)

    private static func plain(_ text: String) -> [String] { SearchText.tokens(text).filter { !$0.joined }.map(\.text) }

    /// Before "I will" these make it no promise: "if I will", "he said I will".
    private static let doubts: Set<String> = [
        "if", "whether", "unless", "said", "says", "told", "dont", "doubt", "not", "doesnt", "didnt", "hope", "wish", "maybe", "he", "she", "they",
    ]

    /// "I will send it", but not "if I will" or "I will be late".
    static func isPromise(_ text: String) -> Bool {
        // Most lines have none of these words, and this is run on all of them.
        guard text.utf8.count >= 12, promise.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { return false }
        var sentences: [(text: String, isAsked: Bool)] = []
        var current = ""
        for character in text {
            if ".?!".contains(character) {
                sentences.append((current, character == "?"))
                current = ""
            } else {
                current.append(character)
            }
        }
        sentences.append((current, false))
        return sentences.contains { sentence in
            guard !sentence.isAsked, let match = promise.firstMatch(in: sentence.text, range: NSRange(sentence.text.startIndex..., in: sentence.text)),
                let place = Range(match.range, in: sentence.text)
            else { return false }
            // Only what is said right before it: "it is not ready, so I will fix it".
            let before = SearchText.tokens(String(sentence.text[..<place.lowerBound].split(separator: ",").last ?? "")).map(\.text)
            let near = before.split(omittingEmptySubsequences: false, whereSeparator: { ["so", "but", "and", "because", "then"].contains($0) }).last ?? []
            return !near.suffix(8).contains(where: doubts.contains)
        }
    }
}
