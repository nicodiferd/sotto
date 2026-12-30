import CryptoKit
import Foundation

/// Reads the meetings for what the owner may have to do, away from the main
/// thread. A task of the notes is only certain when the transcript bears it out.
actor TodoFinder {
    struct Input: Sendable {
        var meetings: [Meeting]
        var segments: [String: [MeetingSegment]]
        var sides: [String: MeetingSide]
        var terms: [VocabularyTerm]
        /// What the notes call the owner.
        var own: String
        /// What was judged before, by what it was judged on, with the lines it rests on.
        var known: [Data: (isMaybe: Bool, lines: [String])] = [:]
    }

    /// Something in a meeting, as it is there now.
    struct Found: Equatable {
        var source: Todo.Source
        var meetingID: String
        var at: Date
        var text: String
        var quote: String?
        var lines: [String] = []
        var note: String?
        var who: String
        var speaker: String?
        var isMaybe: Bool
        var day: String?
        var done: Date?
        /// Only its tick is left: the notes do not have it any more.
        var isGone = false
        var basis: Data?
        var hit: SearchHit?

        fileprivate var row: Todo { Todo(id: "", source: source, text: text, meetingID: meetingID, lines: lines, who: who, at: at, day: day) }
    }

    private var spoken: [String: (key: Int, found: [TaskTalk.Found])] = [:]
    /// The tasks of each meeting's notes that the transcript does not bear out, by what they were judged on.
    private var doubted: [String: (key: Int, tasks: Set<String>)] = [:]
    /// What was judged in this run of the app, for the lists and for whoever shares notes. In memory, by a hash.
    private static let judged = Judged()
    private final class Judged: @unchecked Sendable {
        private let lock = NSLock()
        private var known: [Data: (isMaybe: Bool, lines: [String])] = [:]
        subscript(basis: Data) -> (isMaybe: Bool, lines: [String])? {
            get { lock.withLock { known[basis] } }
            set { lock.withLock { known[basis] = newValue } }
        }
    }

    func find(_ page: PersonPage, _ input: Input) -> [Found] {
        let book = PeopleBook(terms: input.terms, ownName: input.own)
        let tasks = Dictionary(grouping: page.tasks, by: \.meetingID)
        var found: [Found] = []
        for meeting in input.meetings {
            let segments = input.segments[meeting.id] ?? []
            // One request for all tasks of a meeting: it goes through every line.
            var request: NotesWriter.Request?
            func asked() -> NotesWriter.Request {
                if request == nil { request = MeetingNotes.request(meeting, segments, terms: input.terms, me: input.own) }
                return request!
            }
            let mine = tasks[meeting.id] ?? []
            let written = MeetingNotes.lines(meeting.details.notes ?? "").map(\.text)
            let heard = said(meeting, segments, book)
            for task in mine where task.origin == .notes {
                // Only a tick, and its line is found below.
                if task.hit?.field != .note, let line = task.done?.line, heard.contains(where: { $0.lines.last == line }) { continue }
                found.append(note(task, written, meeting, segments, input, asked))
            }
            // Said and written down is one thing: 4.0 only ticks the one of the notes.
            let noted = found.filter { $0.meetingID == meeting.id }
            let ticks = Dictionary(mine.filter { $0.origin == .words }.compactMap { task in task.hit.map { ($0.line, task) } }, uniquingKeysWith: { first, _ in first })
            var seen = Set<String>()
            for one in heard {
                let line = one.lines.last ?? ""
                // Its own, or the one of a task the notes have lost since.
                let tick = meeting.details.done?.first { $0.line == line } ?? ticks[line]?.done
                seen.insert(line)
                let speaker = segments.first { $0.id == line }?.speaker
                found.append(Found(
                    source: .said, meetingID: meeting.id, at: meeting.createdAt, text: one.text, quote: one.quote, lines: one.lines, who: speaker.map(meeting.name) ?? SearchItem.me, speaker: speaker,
                    isMaybe: true, day: TaskDay.read(one.text, on: meeting.createdAt), done: tick?.at ?? noted.first { $0.done != nil && Todo.isSame($0.row, Todo(id: "", source: .said, text: one.text, meetingID: meeting.id, lines: one.lines, at: meeting.createdAt, day: TaskDay.read(one.text, on: meeting.createdAt))) }?.done,
                    hit: ticks[line]?.hit ?? Self.hit(meeting, segments.first { $0.id == one.lines.first })))
            }
            // Ticked off in 4.0, which listed more of what was said.
            for (line, task) in ticks where !seen.contains(line) && task.done != nil {
                found.append(Found(
                    source: .said, meetingID: meeting.id, at: meeting.createdAt, text: task.text, quote: task.text, lines: [line], who: task.who, speaker: task.speaker,
                    isMaybe: true, done: task.done?.at, hit: task.hit))
            }
        }
        let there = Set(input.meetings.map(\.id))
        spoken = spoken.filter { there.contains($0.key) }
        return found
    }

    // MARK: Everybody's

    /// What the meeting page, other people's pages and answers may not show as certain: the
    /// rows under Action items, as they are written there, that fail the test of the owner's list.
    /// Lets the owner's list go first between two meetings.
    func doubts(_ input: Input) async -> [String: Set<String>] {
        var all: [String: Set<String>] = [:]
        for meeting in input.meetings {
            let rows = Self.taskRows(meeting.details.notes ?? "")
            guard !rows.isEmpty else { continue }
            let segments = input.segments[meeting.id] ?? []
            let lines = (input.sides[meeting.id]?.lines ?? []).filter { $0.isShown && $0.section == MeetingKind.tasks }
            var hasher = Hasher()
            hasher.combine(rows)
            hasher.combine(segments)
            hasher.combine(meeting.details.speakerNames)
            hasher.combine(meeting.details.dictated)
            hasher.combine(meeting.details.unsure)
            hasher.combine(lines.map { [$0.text, $0.state.rawValue] + $0.sources })
            hasher.combine(input.own)
            hasher.combine(input.terms.filter(\.enabled).map { [$0.text] + $0.aliases })
            let key = hasher.finalize()
            if let known = doubted[meeting.id], known.key == key {
                all[meeting.id] = known.tasks
                continue
            }
            await Task.yield()
            let tasks = Self.doubts(meeting, input)
            doubted[meeting.id] = (key, tasks)
            all[meeting.id] = tasks
        }
        let there = Set(input.meetings.map(\.id))
        doubted = doubted.filter { there.contains($0.key) }
        return all.filter { !$0.value.isEmpty }
    }

    /// The same for one meeting, at once: for a copy or a file that has to say what the page says.
    static func doubts(_ meeting: Meeting, _ input: Input) -> Set<String> {
        let segments = input.segments[meeting.id] ?? []
        let lines = (input.sides[meeting.id]?.lines ?? []).filter { $0.isShown && $0.section == MeetingKind.tasks }
        var request: NotesWriter.Request?
        func asked() -> NotesWriter.Request {
            if request == nil { request = MeetingNotes.request(meeting, segments, terms: input.terms, me: input.own) }
            return request!
        }
        return Set(taskRows(meeting.details.notes ?? "").filter { row in
            let line = lines.first { $0.text.trimmingCharacters(in: .whitespaces) == row }
            if line?.isUsers == true { return false }
            guard let colon = row.firstIndex(of: ":"), row.distance(from: row.startIndex, to: colon) <= 60 else { return true }
            let (who, what) = (String(row[..<colon]), row[row.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            // "Dana and Marek" is certain when it holds for one of them, as on the page of that one.
            return !Set([who] + PersonPage.owners(who)).sorted().contains { verdict(what, $0, meeting, segments, input, line?.sources ?? [], asked).isSure }
        })
    }

    /// The lines of the talk a note is nearest to. For comparing two notes, never as a source.
    static func place(_ row: String, isTask: Bool, _ request: NotesWriter.Request) -> [String] {
        let colon = isTask ? row.firstIndex(of: ":") : nil
        let item = NotesWriter.Item(
            kind: isTask ? .task : .decided, who: colon.map { String(row[..<$0]) }, text: TodoText.undated(colon.map { String(row[row.index(after: $0)...]) } ?? row), lines: [])
        let numbers = Set(NotesWriter.closest(item, request.lines))
        return request.lines.filter { numbers.contains($0.number) }.flatMap(\.segments)
    }

    private var placed: [String: (key: Int, lines: [String])] = [:]

    /// The same for tasks that rest on no line, where the owner has decided about one: by `TodoSync.place`.
    func places(_ rows: [Todo], _ found: [Found], _ input: Input) -> [String: [String]] {
        var places: [String: [String]] = [:]
        let decided = Dictionary(grouping: rows.filter { $0.isDecided && $0.source == .notes }) { $0.meetingID ?? "" }
        for meeting in input.meetings {
            guard let rows = decided[meeting.id] else { continue }
            let segments = input.segments[meeting.id] ?? []
            let key = segments.hashValue
            var request: NotesWriter.Request?
            for row in rows + found.filter({ $0.meetingID == meeting.id && $0.source == .notes }).map(\.row) where row.lines.isEmpty {
                let name = TodoSync.place(row)
                if let known = placed[name], known.key == key { places[name] = known.lines; continue }
                if request == nil { request = MeetingNotes.request(meeting, segments, terms: input.terms, me: input.own) }
                let lines = Self.place("\(row.who): \(row.text)", isTask: true, request!)
                (placed[name], places[name]) = ((key, lines), lines)
            }
        }
        return places
    }

    /// The rows under Action items.
    static func taskRows(_ notes: String) -> [String] {
        var section = ""
        return MeetingNotes.lines(notes).compactMap { line in
            if case .heading(let title) = line { section = title.lowercased(); return nil }
            return section == MeetingKind.tasks.lowercased() ? line.text.trimmingCharacters(in: .whitespaces) : nil
        }
    }

    // MARK: Said

    private func said(_ meeting: Meeting, _ segments: [MeetingSegment], _ book: PeopleBook) -> [TaskTalk.Found] {
        // Several voices at the microphone, and nobody said which is the owner's.
        guard meeting.details.askMe?.isEmpty ?? true else { return [] }
        var hasher = Hasher()
        hasher.combine(segments)
        hasher.combine(meeting.details.speakerNames)
        hasher.combine(meeting.details.dictated)
        hasher.combine(meeting.details.unsure)
        hasher.combine(book.owner)
        let key = hasher.finalize()
        if let known = spoken[meeting.id], known.key == key { return known.found }
        let lines = meeting.marked(segments).spoken
        // A line that is only maybe theirs is no promise of theirs.
        let own = Set(Set(lines.map(\.speaker)).filter { !$0.hasSuffix(MeetingSegment.maybe) && book.person(named: meeting.name(for: $0))?.isMe == true })
        let found = own.isEmpty ? [] : TaskTalk.find(lines.map { TaskTalk.Line(id: $0.id, isMine: own.contains($0.speaker), text: $0.text) })
        spoken[meeting.id] = (key, found)
        return found
    }

    private static func hit(_ meeting: Meeting, _ line: MeetingSegment?) -> SearchHit? {
        line.map {
            SearchHit(
                item: "m:" + meeting.id, source: .meeting, line: $0.id, field: .spoken, date: meeting.createdAt, title: meeting.title, speaker: meeting.name(for: $0.speaker), guess: nil,
                start: $0.start, score: 0, reach: .line, near: false, snippet: $0.text, text: $0.text)
        }
    }

    // MARK: From the notes

    private func note(
        _ task: PersonPage.Task, _ written: [String], _ meeting: Meeting, _ segments: [MeetingSegment], _ input: Input, _ request: () -> NotesWriter.Request
    ) -> Found {
        var found = Found(
            source: .notes, meetingID: meeting.id, at: meeting.createdAt, text: task.text, who: task.who, speaker: task.speaker, isMaybe: false, done: task.done?.at, hit: task.hit)
        // A tick whose line is gone opens at the title.
        found.isGone = task.hit?.field != .note
        let row = task.hit.flatMap { hit in hit.line.hasPrefix("note:") ? Int(hit.line.dropFirst(5)) : nil }.flatMap { written.indices.contains($0) ? written[$0] : nil }
        let line = row.flatMap { row in input.sides[meeting.id]?.lines?.first { $0.isShown && $0.section == MeetingKind.tasks && $0.text.trimmingCharacters(in: .whitespaces) == row } }
        found.note = line?.id
        if let line, line.isUsers {
            // Typed, changed or kept by the owner: it is what they say it is.
            found.lines = line.sources
        } else {
            // Whoever wrote it: the transcript has to say so.
            let verdict = Self.verdict(task.text, task.who, meeting, segments, input, line?.sources ?? [], request)
            (found.isMaybe, found.lines, found.basis) = (!verdict.isSure, verdict.lines.isEmpty ? line?.sources ?? [] : verdict.lines, verdict.basis)
        }
        found.day = TaskDay.read(task.text, on: meeting.createdAt)
        // The small model likes to add a day. One that nobody said is none.
        if found.isMaybe, found.day != nil, !Self.isDaySaid(task.text, segments) { found.day = nil }
        return found
    }

    private static func verdict(
        _ text: String, _ who: String, _ meeting: Meeting, _ segments: [MeetingSegment], _ input: Input, _ sources: [String], _ request: () -> NotesWriter.Request
    ) -> (isSure: Bool, lines: [String], basis: Data) {
        var hash = SHA256()
        hash.update(data: Data("1\u{0}\(text)\u{0}\(who)\u{0}\(input.own)\u{0}".utf8))
        for line in segments { hash.update(data: Data("\(line.id)\u{0}\(meeting.name(for: line.speaker))\u{0}\(line.text)\u{0}".utf8)) }
        // What it says itself it rests on is looked at, too.
        for source in sources { hash.update(data: Data("\(source)\u{0}".utf8)) }
        let basis = Data(hash.finalize().prefix(16))
        if let known = judged[basis] { return (!known.isMaybe, known.lines, basis) }
        if let known = input.known[basis] { return (!known.isMaybe, known.lines, basis) }
        let lines = backing(text, who, request(), sources: sources)
        judged[basis] = (lines == nil, lines ?? [])
        return (lines != nil, lines ?? [], basis)
    }

    /// The lines that make a task somebody's: they promised it, or were given it
    /// by name and did not say no, and it was not done on the spot. Nil when
    /// the transcript does not say so.
    /// `sources` are the lines its writer named. They are tried first and prove nothing by themselves.
    static func backing(_ text: String, _ who: String, _ request: NotesWriter.Request, sources: [String] = []) -> [String]? {
        let text = text.replacingOccurrences(of: NotesWriter.noVoice, with: "")
        var item = NotesWriter.Item(kind: .task, who: who, text: TodoText.undated(text), lines: [])
        guard !TaskTalk.isAboutTheMeeting(item.text) else { return nil }
        let named = Set(sources)
        for lines in [request.lines.filter { !named.isDisjoint(with: $0.segments) }.map(\.number), NotesWriter.closest(item, request.lines)] {
            item.lines = lines
            if let held = held(item, who, request) { return held }
        }
        return nil
    }

    private static func held(_ item: NotesWriter.Item, _ who: String, _ request: NotesWriter.Request) -> [String]? {
        guard !item.lines.isEmpty, case .success(let passed) = NotesWriter.check(item, among: request.lines, request) else { return nil }
        // Its day fell away in the check: nobody said it.
        guard TaskDay.read(item.text, on: request.date) == TaskDay.read(passed.text, on: request.date) else { return nil }
        let numbers = Set(passed.lines)
        let cited = Set(request.lines.indices.filter { numbers.contains(request.lines[$0].number) })
        guard TaskTalk.isTakenOn(item.text, by: who == SearchItem.me ? request.me : who, request.lines.map { ($0.speaker, $0.text) }, cited: cited) else { return nil }
        return request.lines.filter { numbers.contains($0.number) }.flatMap(\.segments)
    }

    private static func isDaySaid(_ text: String, _ segments: [MeetingSegment]) -> Bool {
        let days = TodoText.days(text)
        let numbers = Set(SearchText.tokens(TodoText.undated(text)).map(\.text).filter { $0.contains(where: \.isNumber) })
        guard !days.isEmpty || !numbers.isEmpty else { return false }
        return segments.contains { line in
            let said = Set(SearchText.tokens(line.text).map(\.text))
            return days.isSubset(of: said) && numbers.isSubset(of: said)
        }
    }

    // MARK: Whose it is

    /// For rows that are not the owner's: the one other person the transcript gives them to.
    func owners(of rows: [Todo], _ input: Input) -> [String: (name: String, voice: String?)] {
        let book = PeopleBook(terms: input.terms, ownName: input.own)
        var result: [String: (name: String, voice: String?)] = [:]
        for row in rows {
            guard let meeting = input.meetings.first(where: { $0.id == row.meetingID }) else { continue }
            let segments = input.segments[meeting.id] ?? []
            let request = MeetingNotes.request(meeting, segments, terms: input.terms, me: input.own)
            let others = (request.people + request.listed).filter { name in book.person(named: name).map { !$0.isMe } ?? false }
            let theirs = others.filter { Self.backing(row.text, $0, request) != nil }
            // Two who may be meant are nobody.
            guard theirs.count == 1, let name = theirs.first else { continue }
            result[row.id] = (name, request.lines.first { $0.speaker == name }?.voice)
        }
        return result
    }
}

/// Brings the saved rows up to date with what the meetings have now. No row of
/// a task that was certain ever goes: it is found again, belongs to somebody
/// else, was taken out by the owner, or stays and says that the notes lost it.
enum TodoSync {
    struct Result {
        var changed: [Todo] = []
        var gone: Set<String> = []
        /// Done already in other words: the meeting has to hear of it, too.
        var ticked: [Todo] = []
        var hits: [String: SearchHit] = [:]
    }

    static func merged(
        _ found: [TodoFinder.Found], _ rows: [Todo], meetings: Set<String>, sides: [String: MeetingSide], notes: (String) -> String?, start: Date, places: [String: [String]] = [:]
    ) -> Result {
        var result = Result()
        let saved = Dictionary(grouping: rows.filter { $0.source != .added && $0.meetingID.map(meetings.contains) ?? false }) { $0.meetingID! }
        let fresh = Dictionary(grouping: found, by: \.meetingID)
        for id in Set(saved.keys).union(fresh.keys) {
            let (found, rows) = (fresh[id] ?? [], saved[id] ?? [])
            let pairs = pairs(found, rows, places)
            // What the notes still have in its own words is not what a new line means.
            let there = Set(found.indices.filter { found[$0].source == .notes && !found[$0].isGone }.compactMap { pairs[$0] })
            let before = rows.indices.filter { rows[$0].isDecided && !there.contains($0) }.map { rows[$0] }
            let fresh = found.indices.filter { pairs[$0] == nil }.map { found[$0].row }
            for (at, one) in found.enumerated() {
                let row: Todo
                if let old = pairs[at] {
                    let isShared = one.source == .said && found.filter { $0.source == .said && $0.lines.last == one.lines.last }.count > 1
                    row = updated(rows[old], one, isShared: isShared)
                    if row != rows[old] { result.changed.append(row) }
                    if one.source == .notes, row.doneAt != nil, one.done == nil { result.ticked.append(row) }
                } else {
                    row = told(new(one, start: start), rows, before, fresh, places)
                    result.changed.append(row)
                    if row.doneAt != nil, one.done == nil { result.ticked.append(row) }
                }
                result.hits[row.id] = one.hit
            }
            let kept = Set(pairs.compactMap { $0 })
            for (at, row) in rows.enumerated() where !kept.contains(at) {
                switch row.source {
                case .said:
                    // It was never more than a line of the transcript, and the line is not theirs any more.
                    if !row.isDecided { result.gone.insert(row.id) }
                default:
                    guard let row = left(row, notes(id), sides[id]) else {
                        result.gone.insert(row.id)
                        continue
                    }
                    if row != rows[at] { result.changed.append(row) }
                }
            }
        }
        return result
    }

    /// The notes come a minute after the transcript, and may say in other words
    /// what the owner has decided about already.
    private static func told(_ row: Todo, _ rows: [Todo], _ before: [Todo], _ fresh: [Todo], _ places: [String: [String]]) -> Todo {
        var known = rows.first { $0.isDecided && !$0.isDone && isSameWords($0, row) } ?? before.first { isSameWords($0, row) }
        if known == nil {
            // In other words. Only when neither of the two could mean anything else: a task too many costs a click, one too few is lost.
            let near = before.filter { isNear($0, row, places) }
            if Todo.grouped(near).count == 1, fresh.filter({ isNear(near[0], $0, places) }).count == 1 { known = near.first { !$0.isDone } ?? near[0] }
        }
        guard let known else { return row }
        var row = row
        (row.answer, row.givenTo, row.givenVoice, row.later, row.isKept) = (known.answer, known.givenTo, known.givenVoice, known.later, known.isKept)
        if row.doneAt == nil { row.doneAt = known.doneAt }
        return row
    }

    /// Nearly the same words, or half of them from the very same lines, and never another name, number or day.
    /// Without looking at the line it was said in: one line can hold two tasks.
    private static func isSameWords(_ one: Todo, _ two: Todo) -> Bool {
        one.day == two.day && TodoText.marks(one.text) == TodoText.marks(two.text) && TodoText.saysSame(one.text, two.text)
    }

    /// What the owner ticked or answered only counts for a new wording that has every word of the
    /// shorter one: "order nails for the fence" is not done because "order paint for the fence" is.
    /// Another verb is allowed when both come from the same place in the talk.
    fileprivate static func isNear(_ one: Todo, _ two: Todo, _ places: [String: [String]]) -> Bool {
        guard TodoText.marks(one.text) == TodoText.marks(two.text), one.day == two.day || one.day == nil || two.day == nil else { return false }
        let share = NotesWriter.overlap(one.text, two.text)
        if one.isDecided || two.isDecided {
            func lines(_ row: Todo) -> [String] { row.lines.isEmpty ? places[place(row)] ?? [] : row.lines }
            if TodoText.isOtherVerb(one.text, two.text), !Set(lines(one)).isDisjoint(with: lines(two)) { return true }
            return share == 1 && min(TodoText.words(one.text).count, TodoText.words(two.text).count) >= 2
        }
        return share >= (Set(one.lines).isDisjoint(with: two.lines) ? 0.75 : 0.5)
    }

    static func place(_ row: Todo) -> String { "\(row.meetingID ?? "")\u{0}\(row.text)" }

    /// 4.0 had it on Home for a day that is not long past: it stays there, also when nobody is sure.
    private static func isFromBefore(_ one: TodoFinder.Found, _ start: Date) -> Bool {
        one.at < start && one.isMaybe && one.source == .notes && (one.day.flatMap { TodoDay.ahead($0, now: start) }).map { $0 >= -TodoLists.oldAfter } ?? false
    }

    /// From two weeks and more before the list was there: such a maybe starts under Older. A newer
    /// one, from this afternoon perhaps, is a question like any other and stands under Maybe.
    private static func isOld(_ one: TodoFinder.Found, _ start: Date) -> Bool {
        one.at < start.addingTimeInterval(-14 * 86_400) && one.isMaybe && !isFromBefore(one, start)
    }

    private static func new(_ one: TodoFinder.Found, start: Date) -> Todo {
        Todo(
            id: UUID().uuidString, source: one.source, text: one.text, quote: one.quote, meetingID: one.meetingID, lines: one.lines, note: one.note, who: one.who, speaker: one.speaker,
            at: one.at, day: one.day, isMaybe: one.isMaybe, isFromBefore: isFromBefore(one, start) ? true : nil, isOld: isOld(one, start) ? true : nil, isGone: one.isGone ? true : nil, doneAt: one.done, basis: one.basis)
    }

    private static func updated(_ row: Todo, _ one: TodoFinder.Found, isShared: Bool) -> Todo {
        var new = row
        (new.who, new.speaker, new.at) = (one.who, one.speaker, one.at)
        new.note = one.note ?? row.note
        new.isGone = one.isGone ? true : nil
        new.isHidden = nil
        // Without a tick and in other words it was written again. In the same words the tick was taken back.
        if !isShared, one.done != nil || one.source == .said || one.text == row.text { new.doneAt = one.done }
        // Certain now, or back in the notes: nothing that has to wait among the older ones.
        if (row.isMaybe && !one.isMaybe) || (row.isGone == true && !one.isGone) { new.isOld = nil }
        // What held keeps its own words when the new ones do not. Up to 4.1 a row could be certain
        // without having been held against the transcript: it has no basis, and the new words count.
        if one.isGone || (!row.isMaybe && one.isMaybe && one.text != row.text && (row.basis != nil || row.isDecided)) { return new }
        (new.text, new.quote, new.day, new.isMaybe, new.basis) = (one.text, one.quote, one.day, one.isMaybe, one.basis)
        if !one.lines.isEmpty { new.lines = one.lines }
        return new
    }

    /// A row whose task the notes do not list for the owner any more. Nil when it is somebody else's now.
    private static func left(_ row: Todo, _ notes: String?, _ side: MeetingSide?) -> Todo? {
        var new = row
        func isIt(_ line: String) -> Bool {
            let what = line.firstIndex(of: ":").map { line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces) } ?? line
            return TodoText.undated(what) == TodoText.undated(row.text)
        }
        if side?.lines?.contains(where: { $0.state == .hidden && $0.section == MeetingKind.tasks && ($0.id == row.note || isIt($0.text) || $0.original.map(isIt) ?? false) }) == true {
            new.isHidden = true
            return new
        }
        if !row.isDecided {
            var section = ""
            for line in MeetingNotes.lines(notes ?? "") {
                if case .heading(let title) = line { section = title } else if section.lowercased() == MeetingKind.tasks.lowercased(), isIt(line.text) { return nil }
            }
        }
        new.isHidden = nil
        new.isGone = true
        // What new notes do not have any more leaves the open list, unless the owner has touched it. It is still under Older.
        if !row.isSure || (notes != nil && !row.isDecided) { new.isOld = true }
        return new
    }

    /// For each found one the row it was before, by what fits best.
    private static func pairs(_ found: [TodoFinder.Found], _ rows: [Todo], _ places: [String: [String]]) -> [Int?] {
        var pairs = [Int?](repeating: nil, count: found.count)
        var free = Set(rows.indices)
        func give(onlyOne: Bool = false, _ fits: (TodoFinder.Found, Todo) -> Bool) {
            for at in found.indices where pairs[at] == nil {
                let some = free.filter { rows[$0].source == found[at].source && fits(found[at], rows[$0]) }.sorted()
                guard let row = some.first else { continue }
                if onlyOne {
                    guard some.count == 1, found.indices.filter({ pairs[$0] == nil && found[$0].source == rows[row].source && fits(found[$0], rows[row]) }).count == 1 else { continue }
                }
                pairs[at] = row
                free.remove(row)
            }
        }
        func marks(_ one: TodoFinder.Found, _ row: Todo) -> Bool { TodoText.marks(one.text) == TodoText.marks(row.text) }
        func shares(_ one: TodoFinder.Found, _ row: Todo) -> Bool { !Set(one.lines).isDisjoint(with: row.lines) }
        give { $0.note != nil && $0.note == $1.note }
        give { $0.text == $1.text && $0.quote == $1.quote && ($0.source == .notes || shares($0, $1)) }
        give { TodoText.undated($0.text) == TodoText.undated($1.text) }
        give(onlyOne: true) { (TodoText.saysSame($0.text, $1.text) || DoneTask(text: $1.text, who: "", at: .distantPast).matches($0.text)) && marks($0, $1) && TodoText.days($0.text) == TodoText.days($1.text) }
        // Written again in other words, from the very same lines, or in nearly the same words.
        give(onlyOne: true) { TodoSync.isNear($0.row, $1, places) }
        return pairs
    }
}
