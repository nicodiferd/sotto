import Foundation

/// A question about the meetings, read by plain code: who it is about, what
/// time it covers and what kind of answer it wants. The model never decides
/// any of this, so it cannot get it wrong.
struct MeetingQuestion: Equatable {
    enum Wish: String { case said, decided, open, tasks }

    struct Person: Hashable {
        /// Compared like the "said by" filter compares names.
        var key: String
        var name: String
        /// What was typed, when it was spelled another way.
        var typed: String?
    }

    var text: String
    var wish = Wish.said
    /// Only what this person said counts.
    var speaker: Person?
    /// Other people the question names.
    var others: [Person] = []
    /// Someone who is not in any meeting: there is nothing to answer.
    var stranger: String?
    /// The words that carry the topic, folded.
    var topic: [String] = []
    var from: Date?
    /// Exclusive.
    var to: Date?
    /// The time as understood, to show with the answer: "Dec 7 to Dec 13".
    var time: String?

    init(
        _ text: String, people: [Person], now: Date = Date(), calendar: Calendar = .current,
        isEveryday: (String) -> Bool = { _ in false }
    ) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = SearchText.tokens(text).filter { !$0.joined }
        var words = tokens.map(\.text)
        let utf8 = Array(text.utf8)
        let capital = tokens.map { token -> Bool in
            String(decoding: utf8[token.start..<token.end], as: UTF8.self).first?.isUppercase ?? false
        }
        var used = Set<Int>()

        if let found = Self.time(words, now: now, calendar: calendar) {
            (from, to, time) = (found.from, found.to, found.title)
            used.formUnion(found.words)
        }

        // Names, exact first, then the way they sound or are misspelled.
        var parts: [String: Person] = [:]
        for person in people {
            for part in SearchText.tokens(person.name).filter({ !$0.joined }).map(\.text) where part.count >= 2 && parts[part] == nil {
                parts[part] = person
            }
        }
        func speaks(after index: Int) -> Bool {
            let before = index > 0 ? words[index - 1] : ""
            if before == "to", index > 1, words[index - 2] == "according" { return true }
            // "did Dana say", "Dana said", "has Dana promised", "Dana's opinion".
            let next = words[(index + 1)...].prefix(3).prefix { !["we", "you", "they", "he", "she"].contains($0) }
            return next.contains { Self.speech.contains($0) }
        }
        var named: [(index: Int, person: Person)] = []
        for (index, word) in words.enumerated() where !used.contains(index) && !Self.idle.contains(word) {
            // "will" and "mark" are names only when written like one.
            if let person = parts[word], capital[index] || !isEveryday(word) {
                if named.last?.person.key != person.key { named.append((index, person)) }
                used.insert(index)
                continue
            }
            let looksLikeName = capital[index] && index > 0
            guard word.count >= 4, looksLikeName || !isEveryday(word), looksLikeName || speaks(after: index) else { continue }
            if let close = Self.closest(word, in: Array(parts.keys)), var person = parts[close] {
                person.typed = String(decoding: utf8[tokens[index].start..<tokens[index].end], as: UTF8.self)
                named.append((index, person))
                used.insert(index)
            } else if speaks(after: index), looksLikeName, stranger == nil {
                stranger = String(decoding: utf8[tokens[index].start..<tokens[index].end], as: UTF8.self)
            }
        }
        // "What did I promise" is about the user's own lines.
        if let index = words.firstIndex(of: "i"), index > 0, speaks(after: index),
            let me = people.first(where: { $0.key == SearchText.nameKey(SearchItem.me) })
        {
            named.append((index, me))
        }
        if let first = named.first(where: { speaks(after: $0.index) }) {
            speaker = first.person
            others = named.map(\.person).filter { $0.key != first.person.key }
        } else {
            others = named.map(\.person)
        }

        if words.contains(where: Self.openWords.contains) || text.lowercased().contains("still need") {
            wish = .open
        } else if words.contains(where: Self.taskWords.contains) || text.lowercased().contains("take on")
            || text.lowercased().contains("taken on")
        {
            wish = .tasks
        } else if words.contains(where: Self.decisionWords.contains) {
            wish = .decided
        }

        for index in used { words[index] = "" }
        var seen = Set<String>()
        topic = words.filter {
            !$0.isEmpty && ($0.count > 1 || $0.first!.isNumber) && !Self.idle.contains($0) && !Self.speech.contains($0)
                && !Self.openWords.contains($0) && !Self.taskWords.contains($0) && !Self.decisionWords.contains($0)
                && seen.insert($0).inserted
        }
    }

    /// Nothing to look for: "what did they say?"
    var isEmpty: Bool { topic.isEmpty && speaker == nil && others.isEmpty && from == nil && wish == .said }

    // MARK: Words

    static let speech: Set<String> = [
        "say", "said", "says", "saying", "tell", "told", "think", "thinks", "thought", "feel", "feels", "felt", "want", "wants",
        "wanted", "mention", "mentioned", "suggest", "suggested", "propose", "proposed", "promise", "promised", "offer", "offered",
        "agree", "agreed", "ask", "asked", "like", "liked", "prefer", "preferred", "argue", "argued", "recommend", "recommended",
        "explain", "explained", "answer", "answered", "report", "reported", "commit", "committed", "opinion", "view", "views",
        "need", "needed", "claim", "claimed", "worry", "worried", "talk", "talked", "taken", "take", "took", "respond", "responded",
    ]
    static let openWords: Set<String> = ["open", "undecided", "unresolved", "unanswered", "pending", "outstanding", "unclear"]
    static let taskWords: Set<String> = ["promise", "promised", "tasks", "task", "todo", "todos", "action", "actions", "commit", "committed"]
    static let decisionWords: Set<String> = [
        "decide", "decided", "decides", "decision", "decisions", "agree", "agreed", "choose", "chose", "chosen", "settle", "settled",
        "conclude", "concluded", "conclusion",
    ]
    /// Words every question has and no line is found by.
    static let idle: Set<String> = Set(
        """
        a an the and or but if so of in on at to for from by with about into over under than then as is are was were be been being \
        am do does did done doing has have had having will would can could should shall may might must what when where who whom whose \
        which why how many much long often i me my mine we us our ours you your yours he him his she her hers it its they them their \
        this that these those there here not no yes any anyone anybody anything some someone somebody something everyone everybody \
        everything all also just only still yet ever never again now up down out off more most less least very really please s t re ve \
        ll d m don didn doesn isn wasn aren weren hasn haven won meeting meetings call calls know find show give get got go going went \
        come came make made happen happened come up thing things new one ones time times people person regarding concerning far
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func closest(_ word: String, in names: [String]) -> String? {
        func sound(_ text: String) -> UInt64 {
            var text = text
            return text.withUTF8 { SearchText.sound($0) }
        }
        let letters = word.unicodeScalars.map(\.value)
        let own = sound(word)
        let limit = letters.count >= 7 ? 2 : 1
        return names.compactMap { name -> (String, Int)? in
            guard name.count >= 3 else { return nil }
            let steps = SearchText.distance(letters, name.unicodeScalars.map(\.value), limit: 3)
            if own != 0, own == sound(name), steps <= 3 { return (name, steps) }
            return steps <= limit ? (name, steps + 1) : nil
        }
        .min { ($0.1, $0.0) < ($1.1, $1.0) }?.0
    }

    // MARK: Time

    private static let numbers = [
        "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "couple": 2, "few": 3,
    ]
    private static let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let months = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]

    /// The first time the question names, as whole days in the past.
    static func time(_ words: [String], now: Date, calendar: Calendar)
        -> (from: Date, to: Date?, title: String, words: Set<Int>)?
    {
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int, from start: Date? = nil) -> Date {
            calendar.date(byAdding: .day, value: offset, to: start ?? today) ?? today
        }
        func title(_ from: Date, _ to: Date?) -> String {
            func short(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }
            guard let to else { return "since \(short(from))" }
            let last = day(-1, from: to)
            return last <= from ? "on \(short(from))" : "\(short(from)) to \(short(last))"
        }
        func span(_ from: Date, _ to: Date?, _ used: ClosedRange<Int>) -> (Date, Date?, String, Set<Int>) {
            (from, to, title(from, to), Set(used))
        }
        let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today
        let month = calendar.dateInterval(of: .month, for: now)?.start ?? today
        let year = calendar.dateInterval(of: .year, for: now)?.start ?? today

        for (index, word) in words.enumerated() {
            let before = index > 0 ? words[index - 1] : ""
            let after = index + 1 < words.count ? words[index + 1] : ""
            switch word {
            case "today": return span(today, day(1), index...index)
            case "yesterday": return span(day(-1), today, index...index)
            case "last", "past", "previous", "this":
                let isThis = word == "this"
                switch after {
                case "week":
                    if word == "past" { return span(day(-6), day(1), index...index + 1) }
                    let start = isThis ? week : calendar.date(byAdding: .weekOfYear, value: -1, to: week) ?? week
                    return span(start, calendar.date(byAdding: .weekOfYear, value: 1, to: start), index...index + 1)
                case "month":
                    let start = isThis ? month : calendar.date(byAdding: .month, value: -1, to: month) ?? month
                    return span(start, calendar.date(byAdding: .month, value: 1, to: start), index...index + 1)
                case "year":
                    let start = isThis ? year : calendar.date(byAdding: .year, value: -1, to: year) ?? year
                    return span(start, calendar.date(byAdding: .year, value: 1, to: start), index...index + 1)
                default: break
                }
                if let weekday = days.firstIndex(of: after) {
                    let start = lastDay(weekday, today: today, calendar: calendar)
                    return span(start, day(1, from: start), index...index + 1)
                }
                // "the last three weeks"
                if !isThis, index + 2 < words.count, let count = Int(after) ?? numbers[after] {
                    let unit: Calendar.Component?
                    switch words[index + 2] {
                    case "days", "day": unit = .day
                    case "weeks", "week": unit = .weekOfYear
                    case "months", "month": unit = .month
                    default: unit = nil
                    }
                    if let unit, count < 1_000, let start = calendar.date(byAdding: unit, value: -count, to: today) {
                        return span(start, day(1), index...index + 2)
                    }
                }
            default: break
            }
            if let weekday = days.firstIndex(of: word), ["on", "since"].contains(before) {
                let start = lastDay(weekday, today: today, calendar: calendar)
                return span(start, before == "since" ? nil : day(1, from: start), index - 1...index)
            }
            // "in October", but not "the launch in March" that is still to come.
            if let number = months.firstIndex(of: word), ["in", "during", "since", "from", "on", "of"].contains(before) {
                var parts = calendar.dateComponents([.year], from: now)
                parts.month = number + 1
                parts.day = 1
                if let named = Int(after), named > 1_990, named < 2_200 { parts.year = named }
                guard var start = calendar.date(from: parts) else { continue }
                var used = index - 1...index
                if start > now { start = calendar.date(byAdding: .year, value: -1, to: start) ?? start }
                // "on November 12"
                if let number = Int(after), (1...31).contains(number) {
                    used = index - 1...index + 1
                    let exact = day(number - 1, from: start)
                    return span(exact, before == "since" ? nil : day(1, from: exact), used)
                }
                return span(start, before == "since" ? nil : calendar.date(byAdding: .month, value: 1, to: start), used)
            }
        }
        return nil
    }

    private static func lastDay(_ weekday: Int, today: Date, calendar: Calendar) -> Date {
        let current = calendar.component(.weekday, from: today) - 1
        let back = (current - weekday + 7) % 7
        return calendar.date(byAdding: .day, value: -(back == 0 ? 7 : back), to: today) ?? today
    }
}
