import Foundation

/// One thing to do, as it is saved: a task the owner added, one from the notes
/// of a meeting, or something they said. One row for each place it comes from.
/// What the list shows is made from these, see `TodoItem`.
///
/// Sealed as JSON: a new field has to be optional.
struct Todo: Codable, Equatable, Identifiable {
    enum Source: String, Codable {
        case added, notes, said
    }

    /// What the owner said about it. It holds until they take it back.
    enum Answer: String, Codable {
        case notTask, notMine
        /// Cleared away with the older ones.
        case cleared
    }

    var id: String
    var source: Source
    /// The words of the notes or of the owner. For something said, a piece of `quote`.
    var text: String
    /// The whole sentence it was said in.
    var quote: String?
    var meetingID: String?
    /// The lines of the transcript it rests on.
    var lines: [String] = []
    /// The line of the notes it is, by `NoteLine.id`.
    var note: String?
    /// The name and the voice it belongs to in its meeting.
    var who = ""
    var speaker: String?
    /// When the meeting was, or when it was added.
    var at: Date
    /// By when, as "2027-01-04". Only a day that was said.
    var day: String?
    /// Nobody knows for sure that it is something to do.
    var isMaybe = false
    /// The owner said yes to a maybe.
    var isKept: Bool?
    /// 4.0 had it on Home, and it is for a day that was named: it stays in the
    /// list, although nobody knows for sure.
    var isFromBefore: Bool?
    /// It starts among the older ones, whatever its date.
    var isOld: Bool?
    /// The notes were written again and do not have it any more.
    var isGone: Bool?
    /// The owner took its line out of the notes.
    var isHidden: Bool?
    var answer: Answer?
    /// For `notMine`: whose it is, when that is known.
    var givenTo: String?
    var givenVoice: String?
    /// Hidden until this day.
    var later: String?
    var doneAt: Date?
    /// What it was judged by, so that it is only judged again when that changes.
    var basis: Data?

    var isDone: Bool { doneAt != nil }
    /// New notes do not have it any more, and the owner never touched it.
    var isLost: Bool { isGone == true && !isDecided }
    /// It belongs in the list, and not under Maybe.
    var isSure: Bool { isKept == true || (!isLost && (!isMaybe || isFromBefore == true)) }
    /// The owner decided something about it.
    var isDecided: Bool { answer != nil || isKept == true || later != nil || doneAt != nil }
}

/// Days without a time, so that they stay the same day everywhere.
enum TodoDay {
    static func key(_ date: Date, _ calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(_ key: String, _ calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// How many days from today, below zero when it is over.
    static func ahead(_ key: String, now: Date, _ calendar: Calendar = .current) -> Int? {
        guard let day = date(key, calendar) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: day)).day
    }

    /// "5 days late", "Today", "Thursday", "Jan 4".
    static func words(_ key: String, now: Date = Date(), _ calendar: Calendar = .current) -> String {
        guard let ahead = ahead(key, now: now, calendar), let day = date(key, calendar) else { return "" }
        switch ahead {
        case ..<(-1): return "\(-ahead) days late"
        case -1: return "1 day late"
        case 0: return "Today"
        case 1: return "Tomorrow"
        case 2...6: return day.formatted(.dateTime.weekday(.wide))
        default: return Todo.shortDate(day, now: now)
        }
    }
}

extension Todo {
    /// "Dec 28", with the year only when it is another one.
    static func shortDate(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

/// One line of the list: one thing to do, with every place it comes from.
struct TodoItem: Identifiable, Equatable {
    struct Place: Equatable {
        var meetingID: String
        var title: String
        var date: Date
        /// The notes of this meeting do not have it any more.
        var isGone = false
        /// Where opening it goes.
        var hit: SearchHit?
    }

    /// The id of its oldest row.
    var id: String
    /// Every row in it. What the owner does with the item is done to all of them.
    var ids: [String]
    /// First letter capital, no quotation marks, no date in brackets.
    var text: String
    /// What was said, for something that was only heard.
    var quote: String?
    /// Newest meeting first. Empty for one the owner added.
    var places: [Place] = []
    var date: Date
    /// By when, when a day was said.
    var day: String?
    /// Put off until this day, also when that is over.
    var later: String?
    var isMaybe = false
    var isDone = false
    var doneAt: Date?

    var isAdded: Bool { places.isEmpty }
    var hit: SearchHit? { places.lazy.compactMap(\.hit).first }

    func isPutOff(now: Date = Date()) -> Bool { (later.flatMap { TodoDay.ahead($0, now: now) } ?? 0) > 0 }

    func isLate(now: Date = Date()) -> Bool { !isDone && (day.flatMap { TodoDay.ahead($0, now: now) } ?? 0) < 0 }

    /// The right end of a row: "5 days late", "Today", "Jan 4", "Done", or nothing.
    func dayWords(now: Date = Date()) -> String {
        if isDone { return "Done" }
        return day.map { TodoDay.words($0, now: now) } ?? ""
    }

    /// Where it comes from: "Garden plan, Dec 26".
    func origin(now: Date = Date()) -> String {
        guard let first = places.first else { return "Added \(Todo.shortDate(date, now: now))" }
        if places.allSatisfy(\.isGone) { return "No longer in the notes of \(first.title)" }
        let more = places.count - 1
        return "\(first.title), \(Todo.shortDate(first.date, now: now))" + (more == 0 ? "" : more == 1 ? ", and \(places[1].title)" : ", and \(more) more")
    }
}

/// The saved rows, sorted into what is shown.
struct TodoLists: Equatable {
    /// Certain and open: late ones first, then by day, then the newest.
    var open: [TodoItem] = []
    /// What only may be something to do. Never counted, never on its own in the list.
    var maybe: [TodoItem] = []
    /// Without a day and older than 30 days, and what was only a maybe before 4.1.
    var older: [TodoItem] = []
    /// Put off until a day, the next one first.
    var later: [TodoItem] = []
    /// Newest first.
    var done: [TodoItem] = []

    static let oldAfter = 30

    init() {}

    init(_ rows: [Todo], now: Date = Date(), calendar: Calendar = .current, title: (String) -> String?, hit: (String) -> SearchHit? = { _ in nil }) {
        func isPutOff(_ row: Todo) -> Bool { row.later.flatMap { TodoDay.ahead($0, now: now, calendar) }.map { $0 > 0 } ?? false }
        func isOld(_ row: Todo) -> Bool {
            // What the owner typed or said yes to never leaves by itself.
            if row.source == .added || row.isKept == true { return false }
            // Put off, it comes back to where it is seen.
            if row.later == nil, row.isOld == true { return true }
            if let day = row.day { return (TodoDay.ahead(day, now: now, calendar) ?? 0) < -Self.oldAfter && row.later == nil }
            // Put off until a day: it counts from there.
            let since = max(row.at, row.later.flatMap { TodoDay.date($0, calendar) } ?? row.at)
            return (calendar.dateComponents([.day], from: since, to: now).day ?? 0) > Self.oldAfter
        }
        let there = rows.filter { $0.answer == nil && $0.isHidden != true && ($0.meetingID == nil || title($0.meetingID!) != nil) }
        let waiting = there.filter { !$0.isDone && !isPutOff($0) }
        func items(_ rows: [Todo]) -> [TodoItem] { Todo.grouped(rows).map { TodoItem($0, title: title, hit: hit) } }
        // Joined before it is told which are old: a task from last month that came up again today is not.
        for group in Todo.grouped(waiting) {
            var group = group
            let sure = group.filter(\.isSure)
            // What is certain in one place is certain.
            if !sure.isEmpty, sure.count < group.count { group = sure + group.filter { row in !sure.contains { $0.id == row.id } } }
            let item = TodoItem(group, title: title, hit: hit)
            if group.allSatisfy(isOld) { older.append(item) } else if item.isMaybe { maybe.append(item) } else { open.append(item) }
        }
        later = items(there.filter { !$0.isDone && isPutOff($0) }).sorted { ($0.later ?? "", $0.id) < ($1.later ?? "", $1.id) }
        open.sort { Self.comesFirst($0, $1) }
        maybe.sort { Self.comesFirst($0, $1) }
        // What is certain comes before what is not.
        older.sort { $0.isMaybe != $1.isMaybe ? !$0.isMaybe : ($0.date, $0.id) > ($1.date, $1.id) }
        done = Dictionary(grouping: there.filter(\.isDone)) { $0.doneAt! }.values.flatMap { items($0) }
            .sorted { ($0.doneAt ?? .distantPast, $0.id) > ($1.doneAt ?? .distantPast, $1.id) }
    }

    private static func comesFirst(_ one: TodoItem, _ two: TodoItem) -> Bool {
        switch (one.day, two.day) {
        case let (a?, b?) where a != b: return a < b
        case (_?, nil): return true
        case (nil, _?): return false
        default: return (one.date, one.id) > (two.date, two.id)
        }
    }
}

extension TodoItem {
    /// `rows` say the same thing, the one whose words are shown first.
    init(_ rows: [Todo], title: (String) -> String?, hit: (String) -> SearchHit?) {
        let first = rows[0]
        let oldest = rows.min { ($0.at, $0.id) < ($1.at, $1.id) }!
        self.init(id: oldest.id, ids: rows.map(\.id), text: TodoText.shown(first.text), date: rows.map(\.at).max()!)
        quote = first.source == .said ? first.quote : nil
        day = rows.compactMap(\.day).min()
        // "Tomorrow" was the day after the meeting. The day it was stands at the end of the row.
        if day != nil { text = TodoText.withoutTomorrow(text) }
        later = rows.compactMap(\.later).max()
        isMaybe = !rows.contains(where: \.isSure)
        doneAt = first.doneAt
        isDone = first.isDone
        var seen = Set<String>()
        places = rows.sorted { $0.at > $1.at }.compactMap { row in
            guard let id = row.meetingID, let title = title(id) else { return nil }
            // Said and written down in one meeting is one place.
            guard seen.insert(id).inserted else { return nil }
            let here = rows.filter { $0.meetingID == id }
            return Place(meetingID: id, title: title, date: row.at, isGone: here.contains { $0.source == .notes } && here.allSatisfy { $0.source == .said || $0.isGone == true }, hit: here.compactMap { hit($0.id) }.first)
        }
    }
}

// MARK: Once

extension Todo {
    /// Rows that are one thing to do, together. The notes' words come before what was said.
    static func grouped(_ rows: [Todo]) -> [[Todo]] {
        var groups: [[Todo]] = []
        // Only what begins alike or rests on the same line can be the same: a
        // long list is not compared row by row.
        var places: [String: [Int]] = [:]
        for row in rows.sorted(by: { ($0.source == .said ? 1 : 0, $1.at, $1.id) < ($1.source == .said ? 1 : 0, $0.at, $0.id) }) {
            let mark = TodoText.marks(row.text).sorted().joined(separator: " ")
            let keys = Set(["t:" + row.text] + row.lines.map { "l:" + $0 } + ["w:" + TodoText.words(row.text).filter { !TodoText.isDayWord($0) }.prefix(3).map(TodoText.stem).joined(separator: " ") + "|" + mark])
            let near = Set(keys.flatMap { places[$0] ?? [] }).sorted()
            let at = near.first { groups[$0].allSatisfy { isSame($0, row) } } ?? groups.count
            if at == groups.count { groups.append([row]) } else { groups[at].append(row) }
            for key in keys where places[key]?.contains(at) != true { places[key, default: []].append(at) }
        }
        return groups
    }

    /// Whether two rows are the same thing to do. When in doubt they are two:
    /// one shown twice costs a click, two shown as one lose a task.
    static func isSame(_ one: Todo, _ two: Todo) -> Bool {
        // What the owner typed twice they meant twice, unless it is letter for letter the same.
        if one.source == .added, two.source == .added { return one.text == two.text && one.day == two.day }
        let isHere = one.meetingID != nil && one.meetingID == two.meetingID
        // Said, and written down from that very line.
        if isHere, one.source != two.source, !Set(one.lines).isDisjoint(with: two.lines), NotesWriter.overlap(one.text, two.text) >= 0.5,
            TodoText.marks(one.text) == TodoText.marks(two.text) { return one.day == two.day || one.day == nil || two.day == nil }
        // In one meeting a day may be named once and left out the second time. In two it is another time.
        guard one.day == two.day || (isHere && (one.day == nil || two.day == nil)) else { return false }
        guard TodoText.marks(one.text) == TodoText.marks(two.text), TodoText.days(one.text) == TodoText.days(two.text) || isHere && one.day != two.day else { return false }
        // The day itself is no difference in one meeting, when only one of the two has it.
        return TodoText.saysSame(one.text, two.text, withDays: one.day == two.day)
    }
}

/// How a task is written in the list, and what tells two apart.
enum TodoText {
    private static let bracket = #" ?\((Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{1,2}\)"#

    /// Without the date the notes put in brackets: the row has it at its end.
    static func undated(_ text: String) -> String { text.replacingOccurrences(of: bracket, with: "", options: .regularExpression) }

    static func shown(_ text: String) -> String {
        var text = undated(text).trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, ".,;:".contains(last), !text.hasSuffix("..."), !text.hasSuffix("etc.") { text.removeLast() }
        // "iPhone" keeps its small letter.
        let first = text.prefix { !$0.isWhitespace }
        return first.dropFirst().contains(where: \.isUppercase) ? text : text.prefix(1).uppercased() + text.dropFirst()
    }

    private static let dayWords: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "today", "tonight", "tomorrow", "january", "february", "march", "april", "june", "july", "august",
        "september", "october", "november", "december", "morning", "afternoon", "evening", "week", "month",
    ]

    /// Said with the same words in the same order, give or take an "again" or "the".
    static func saysSame(_ one: String, _ two: String, withDays: Bool = true) -> Bool {
        func said(_ text: String) -> [String] { withDays ? words(text) : words(text).filter { !dayWords.contains($0) && !["by", "on", "before", "until"].contains($0) } }
        let (a, b) = (said(one), said(two))
        return !a.isEmpty && a.count == b.count && zip(a, b).allSatisfy(isSameWord)
    }

    /// The very same word, or one of them more than one: "agenda" is not "agent".
    private static func isSameWord(_ one: String, _ two: String) -> Bool {
        let (short, long) = one.count <= two.count ? (one, two) : (two, one)
        return long == short || (short.count > 2 && (long == short + "s" || long == short + "es"))
    }

    /// "Send Ana the contract" and "email the contract to Ana by Friday": another verb at the start,
    /// and every other word of the shorter one, two at least. The same names and numbers.
    static func isOtherVerb(_ one: String, _ two: String) -> Bool {
        let (a, b) = (words(one), words(two))
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        guard short.count >= 3, marks(one) == marks(two), !isSameWord(short[0], long[0]) else { return false }
        return short.dropFirst().allSatisfy { word in long.dropFirst().contains { isSameWord(word, $0) } }
    }

    /// The same for "contract" and "contracts".
    static func stem(_ word: String) -> String { word.count > 4 && word.hasSuffix("es") ? String(word.dropLast(2)) : word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : word.count > 3 && word.hasSuffix("e") ? String(word.dropLast()) : word }
    static func isDayWord(_ word: String) -> Bool { dayWords.contains(word) || ["by", "on", "before", "until"].contains(word) }

    static func withoutTomorrow(_ text: String) -> String {
        let short = text.replacingOccurrences(of: #",?( (by|until|before))? (today|tonight|tomorrow)( (morning|afternoon|evening|night))?[.!]?$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return short.contains(" ") ? short : text
    }

    /// What tells two texts apart, worked out once for each: the list is made
    /// again with every tick. In memory only, like the texts themselves.
    private struct Signs {
        var words: [String]
        var marks: Set<String>
        var days: Set<String>
    }
    private static let lock = NSLock()
    private static var known: [String: Signs] = [:]

    private static func signs(_ text: String) -> Signs {
        lock.lock()
        defer { lock.unlock() }
        if let known = known[text] { return known }
        if known.count > 20_000 { known = [:] }
        let new = Signs(words: readWords(text), marks: readMarks(text), days: readDays(text))
        known[text] = new
        return new
    }

    static func forget() { lock.withLock { known = [:] } }

    static func words(_ text: String) -> [String] { signs(text).words }
    static func days(_ text: String) -> Set<String> { signs(text).days }
    /// Names and numbers, also the short ones that a comparison of words passes over: "Bo", "v2".
    static func marks(_ text: String) -> Set<String> { signs(text).marks }

    private static func readWords(_ text: String) -> [String] {
        SearchText.tokens(undated(text)).filter { !$0.joined }.map(\.text).filter { !["the", "a", "an", "again", "please", "also", "then", "still", "to", "will"].contains($0) }
    }

    private static func readDays(_ text: String) -> Set<String> { Set(SearchText.tokens(undated(text)).map(\.text)).intersection(dayWords) }

    private static func readMarks(_ text: String) -> Set<String> {
        var found = Set<String>()
        for (index, word) in undated(text).split(whereSeparator: { $0.isWhitespace || "/-,;:()\"\u{201C}\u{201D}".contains($0) }).enumerated() {
            let plain = word.trimmingCharacters(in: .punctuationCharacters).replacingOccurrences(of: "\u{2019}s", with: "").replacingOccurrences(of: "'s", with: "")
            let lower = plain.lowercased()
            guard !plain.isEmpty, !dayWords.contains(lower), !["i", "i'm", "i'll", "i\u{2019}ll"].contains(lower) else { continue }
            if plain.contains(where: \.isNumber) || (index > 0 && plain.first!.isUppercase) || plain.dropFirst().contains(where: \.isUppercase) { found.insert(lower) }
        }
        return found
    }
}
