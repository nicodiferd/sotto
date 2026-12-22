import Foundation

/// A question about the meetings, read by plain code: who it is about, what
/// time it covers and what kind of answer it wants. The model never decides
/// any of this, so it cannot get it wrong.
struct MeetingQuestion: Equatable {
    enum Wish: String { case said, decided, open, tasks, changed }

    struct Person: Hashable {
        /// Compared like the "said by" filter compares names.
        var key: String
        var name: String
        /// What was typed, when it was spelled another way.
        var typed: String?
        /// Other names the lines may use for them.
        var also: [String] = []
    }

    var text: String
    var wish = Wish.said
    /// Only what these people said counts.
    var speakers: [Person] = []
    var speaker: Person? { speakers.first }
    /// Other people the question names.
    var others: [Person] = []
    /// Someone who is not in any meeting: there is nothing to answer.
    var stranger: String?
    /// Names the question is about, also of people who never speak and of places.
    var about: [String] = []
    /// Names that are also ordinary words, such as "Will" and "Mark".
    var ordinaryNames: Set<String> = []
    /// The words that carry the topic, folded.
    var topic: [String] = []
    var from: Date?
    /// Exclusive.
    var to: Date?
    /// The time as understood, to show with the answer: "Dec 7 to Dec 13".
    var time: String?
    /// The time was a bare month or weekday, which may be what the question is
    /// about ("a launch in March") and not when it was talked about.
    var isTimeLoose = false
    /// Only the newest meeting: "in the last meeting".
    var isLatest = false
    /// The same question with those words as its topic.
    var withoutTime: [String] = []

    init(
        _ text: String, people: [Person], now: Date = Date(), calendar: Calendar = .current,
        isEveryday: (String) -> Bool = { _ in false }, isOrdinary: (String) -> Bool = { _ in false }, isKnown: (String) -> Bool = { _ in false }
    ) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = SearchText.tokens(text).filter { !$0.joined }
        var words = tokens.map(\.text)
        let utf8 = Array(text.utf8)
        func raw(_ index: Int) -> String { String(decoding: utf8[tokens[index].start..<tokens[index].end], as: UTF8.self) }
        let capital = tokens.indices.map { raw($0).first?.isUppercase ?? false }
        var used = Set<Int>()

        if let found = Self.time(words, now: now, calendar: calendar) {
            (from, to, time, isTimeLoose) = (found.from, found.to, found.title, found.isLoose)
            used.formUnion(found.words)
            if found.isLoose { withoutTime = found.words.sorted().map { words[$0] }.filter { !Self.idle.contains($0) } }
        }

        // "Who made the last call" is about a decision.
        isLatest = zip(words, words.dropFirst()).contains { ["last", "latest"].contains($0.0) && ["meeting", "call", "sync"].contains($0.1) } && !words.contains("made")
            || text.lowercased().contains("most recent meeting")

        // Names: the longest first, so "Dana Jones" is not Dana Smith.
        let names = people.map { person in (person: person, parts: SearchText.tokens(person.name).filter { !$0.joined }.map(\.text)) }
        for part in names.flatMap(\.parts) where isOrdinary(part) { ordinaryNames.insert(part) }
        let helpers: Set<String> = ["did", "does", "do", "has", "have", "had", "is", "was", "would", "will"]
        func isSubject(_ index: Int) -> Bool {
            guard index > 0, helpers.contains(words[index - 1]) else { return false }
            return words[(index + 1)...].prefix(5).contains { Self.speech.contains($0) || Self.taskWords.contains($0) }
        }
        var named: [(range: Range<Int>, people: [Person])] = []
        var index = 0
        while index < words.count {
            defer { index += 1 }
            guard !used.contains(index), !Self.idle.contains(words[index]) || (capital[index] && index > 0) else { continue }
            var length = 0
            var who: [Person] = []
            for (person, parts) in names where !parts.isEmpty {
                let matched = words[index...].starts(with: parts) ? parts.count : parts.contains(words[index]) && words[index].count >= 2 ? 1 : 0
                if matched > length { (length, who) = (matched, [person]) } else if matched == length, matched > 0 { who.append(person) }
            }
            // "will" and "mark" are names only when written like one.
            if length == 1, ordinaryNames.contains(words[index]), !isSubject(index), !capital[index] || index == 0 { length = 0 }
            if length == 0, words[index].count >= 4, !isEveryday(words[index]), capital[index] && index > 0 || isSubject(index),
                let close = Self.closest(words[index], in: names.flatMap(\.parts))
            {
                who = names.filter { $0.parts.contains(close) }.map(\.person)
                for at in who.indices { who[at].typed = raw(index) }
                length = 1
            }
            guard length > 0 else { continue }
            named.append((index..<index + length, who))
            used.formUnion(index..<index + length)
            index += length - 1
        }

        // Who said it. "Did Dana say" and "did I ask Dana" name the one after
        // the verb; "Dana said" and "Dana's opinion" the one before.
        var chain: [Int] = []
        let me = people.first { $0.key == SearchText.nameKey(SearchItem.me) }
        let asksWho = words.contains("who") || words.contains("whose") || words.contains("anyone") || words.contains("anybody")
        if !asksWho {
            if let place = words.indices.first(where: { $0 > 0 && helpers.contains(words[$0 - 1]) && ["i", "we", "you", "they", "he", "she", "it"].contains(words[$0]) }) {
                // "What do I need to know" asks nothing about what I said.
                if words[place] == "i", let me, words[(place + 1)...].prefix(2).contains(where: Self.ownWords.contains) { speakers = [me] }
            } else if let first = named.indices.first(where: { isSubject(named[$0].range.lowerBound) }) {
                chain = [first]
            } else if let first = named.indices.first(where: { place in
                let range = named[place].range
                if range.lowerBound > 1, words[range.lowerBound - 1] == "to", words[range.lowerBound - 2] == "according" { return true }
                if range.lowerBound > 0, words[range.lowerBound - 1] == "that" { return false }
                return words[range.upperBound...].prefix(2).contains { Self.speech.contains($0) }
            }) {
                chain = [first]
            }
            // "Dana and Marek"
            while let last = chain.last, named.indices.contains(last + 1), named[last + 1].range.lowerBound == named[last].range.upperBound + 1,
                words[named[last].range.upperBound] == "and" { chain.append(last + 1) }
        }
        speakers += chain.flatMap { named[$0].people }
        others = named.indices.filter { !chain.contains($0) }.flatMap { named[$0].people }
        // "Did Omar say": a name right where a speaker belongs, that nothing knows.
        if speakers.isEmpty, let place = words.indices.first(where: {
            !used.contains($0) && capital[$0] && isSubject($0) && !Self.idle.contains(words[$0]) && words[($0 + 1)...].prefix(2).contains(where: Self.speech.contains)
        }), !isKnown(words[place]) {
            stranger = raw(place)
        }

        let lower = text.lowercased()
        if words.contains(where: Self.openWords.contains) || lower.contains("still need") {
            wish = .open
        } else if words.contains(where: Self.taskWords.contains) || lower.contains("take on") || lower.contains("taken on") {
            wish = .tasks
        } else if words.contains(where: Self.changeWords.contains) || lower.contains("over time") || lower.contains("used to be") || words.last == "before" {
            wish = .changed
        } else if words.contains(where: Self.decisionWords.contains) {
            wish = .decided
        }

        let spoken = Set(chain.flatMap { Array(named[$0].range) })
        about = words.indices.filter { index in
            index > 0 && capital[index] && !spoken.contains(index) && !Self.idle.contains(words[index]) && words[index].count > 1
                && !Self.days.contains(words[index]) && !Self.months.contains(words[index])
        }
        .filter { index in
            // People, not "Q3", "CEO" or a street.
            named.contains { $0.range.contains(index) }
                || (words[index].count >= 3 && words[index].allSatisfy(\.isLetter) && raw(index).dropFirst().contains(where: \.isLowercase) && !isOrdinary(words[index]))
        }
        .map { words[$0] }
        for index in used { words[index] = "" }
        var seen = Set<String>()
        let kept = words.filter { !$0.isEmpty && ($0.count > 1 || $0.first!.isNumber || $0.utf8.count > 1) && !Self.idle.contains($0) }
        topic = kept.filter {
            !Self.speech.contains($0) && !Self.changeWords.contains($0) && !Self.openWords.contains($0) && !Self.taskWords.contains($0) && !Self.decisionWords.contains($0)
                && seen.insert($0).inserted
        }
        // "What was the offer?" is about an offer, not about offering.
        if topic.isEmpty, speakers.isEmpty, others.isEmpty, wish != .open {
            topic = kept.filter { !Self.saying.contains($0) && !Self.taskWords.contains($0) && !Self.decisionWords.contains($0) }
        }
    }

    /// Nothing to look for: "what did they say?"
    var isEmpty: Bool { topic.isEmpty && speakers.isEmpty && others.isEmpty && from == nil && !isLatest && wish == .said }

    // MARK: Words

    static let speech: Set<String> = [
        "say", "said", "says", "saying", "tell", "told", "think", "thinks", "thought", "feel", "feels", "felt", "want", "wants",
        "wanted", "mention", "mentioned", "suggest", "suggested", "propose", "proposed", "promise", "promised", "offer", "offered",
        "agree", "agreed", "ask", "asked", "like", "liked", "prefer", "preferred", "argue", "argued", "recommend", "recommended",
        "explain", "explained", "answer", "answered", "report", "reported", "commit", "committed", "opinion", "view", "views",
        "need", "needed", "claim", "claimed", "worry", "worried", "talk", "talked", "taken", "take", "took", "respond", "responded",
    ]
    /// Only ever about speaking, never a topic.
    private static let saying: Set<String> = ["say", "said", "says", "saying", "tell", "told", "think", "thinks", "thought", "talk", "talked", "mention", "mentioned"]
    /// What "I" does when a question is about the user's own lines.
    private static let ownWords: Set<String> = [
        "say", "said", "promise", "promised", "tell", "told", "mention", "mentioned", "suggest", "suggested", "propose", "proposed",
        "ask", "asked", "agree", "agreed", "commit", "committed", "offer", "offered", "decide", "decided", "answer", "answered", "explain",
        "explained", "take", "taken", "report", "reported",
    ]
    static let changeWords: Set<String> = ["change", "changed", "changes", "develop", "developed", "evolve", "evolved", "history", "previously"]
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
        come came make made happen happened come up thing things new one ones time times last latest people person regarding concerning far discuss discussed discussing discussion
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

    struct Span {
        var from: Date?
        var to: Date?
        var title: String
        var words: Set<Int>
        var isLoose = false
    }

    /// The first time the question names, as whole days in the past.
    static func time(_ words: [String], now: Date, calendar: Calendar) -> Span? {
        let today = calendar.startOfDay(for: now)
        func add(_ unit: Calendar.Component, _ count: Int, _ date: Date) -> Date { calendar.date(byAdding: unit, value: count, to: date) ?? date }
        func title(_ from: Date?, _ to: Date?) -> String {
            func short(_ date: Date) -> String {
                calendar.component(.year, from: date) == calendar.component(.year, from: now)
                    ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.month(.abbreviated).day().year())
            }
            guard let from else { return "before \(to.map(short) ?? "")" }
            guard let to else { return "since \(short(from))" }
            let last = add(.day, -1, to)
            return last <= from ? "on \(short(from))" : "\(short(from)) to \(short(last))"
        }
        /// "Since" and "before" in front of a time open one side of it.
        func span(_ from: Date, _ to: Date, _ used: ClosedRange<Int>, loose: Bool = false) -> Span {
            var (from, to, used): (Date?, Date?, Set<Int>) = (from, to, Set(used))
            if let first = used.min(), first > 0 {
                switch words[first - 1] {
                case "since", "after": (to, used) = (nil, used.union([first - 1]))
                case "before", "until": (from, to, used) = (nil, from, used.union([first - 1]))
                case "on", "in", "during", "from", "of": used.insert(first - 1)
                default: break
                }
            }
            return Span(from: from, to: to, title: title(from, to), words: used, isLoose: loose)
        }
        func start(_ unit: Calendar.Component) -> Date { calendar.dateInterval(of: unit, for: now)?.start ?? today }
        /// A bare month or weekday is a time only when something in the past is asked for.
        let past: Set<String> = [
            "did", "was", "were", "had", "said", "decided", "happened", "talked", "discussed", "agreed", "mentioned", "asked", "meeting",
            "meetings", "promised", "decisions", "told", "came",
        ]
        let isPast = words.contains(where: past.contains)

        for (index, word) in words.enumerated() {
            let before = index > 0 ? words[index - 1] : ""
            let after = index + 1 < words.count ? words[index + 1] : ""
            let second = index + 2 < words.count ? words[index + 2] : ""
            switch word {
            case "today": return span(today, add(.day, 1, today), index...index)
            case "yesterday": return span(add(.day, -1, today), today, index...index)
            case "last", "past", "previous", "this":
                let isThis = word == "this"
                let units: [String: Calendar.Component] = ["week": .weekOfYear, "month": .month, "year": .year]
                // "The last week of the trial" is not a time in the calendar.
                if let unit = units[after], second != "of" {
                    if word == "past" { return span(add(unit, -1, add(.day, 1, today)), add(.day, 1, today), index...index + 1) }
                    let from = isThis ? start(unit) : add(unit, -1, start(unit))
                    return span(from, add(unit, 1, from), index...index + 1)
                }
                if after == "quarter" {
                    let month = calendar.component(.month, from: now)
                    let quarter = add(.month, -((month - 1) % 3), start(.month))
                    let from = isThis ? quarter : add(.month, -3, quarter)
                    return span(from, add(.month, 3, from), index...index + 1)
                }
                if let weekday = days.firstIndex(of: after) {
                    let day = lastDay(weekday, today: today, calendar: calendar)
                    return span(day, add(.day, 1, day), index...index + 1)
                }
                // "the last three weeks"
                if !isThis, let count = Int(after) ?? numbers[after], let unit = component(second), count < 1_000 {
                    return span(add(unit, -count, today), add(.day, 1, today), index...index + 2)
                }
            case "ago":
                // "two weeks ago", "a month ago"
                guard index >= 2, let unit = component(words[index - 1]) else { break }
                let number = words[index - 2]
                guard let count = Int(number) ?? numbers[number] ?? (["a", "one"].contains(number) ? 1 : nil), count < 1_000 else { break }
                let then = add(unit, -count, today)
                let whole = unit == .day ? DateInterval(start: then, end: add(.day, 1, then)) : calendar.dateInterval(of: unit, for: then)
                if let whole { return span(whole.start, whole.end, index - 2...index) }
            default: break
            }
            if let weekday = days.firstIndex(of: word), ["on", "since", "before", "after"].contains(before), isPast || before == "since" {
                let day = lastDay(weekday, today: today, calendar: calendar)
                return span(day, add(.day, 1, day), index...index, loose: true)
            }
            // "in October", but not "are we launching in March".
            if let number = months.firstIndex(of: word), ["in", "during", "since", "from", "on", "before", "after"].contains(before) {
                let dayOfMonth = Int(after.trimmingCharacters(in: .letters)).flatMap { (1...31).contains($0) ? $0 : nil }
                let year = Int(dayOfMonth == nil ? after : second).flatMap { (1_990...2_200).contains($0) ? $0 : nil }
                guard isPast || before == "since" || year != nil else { continue }
                var parts = DateComponents(year: year ?? calendar.component(.year, from: now), month: number + 1, day: dayOfMonth ?? 1)
                guard var from = calendar.date(from: parts) else { continue }
                if year == nil, from > now {
                    parts.year = (parts.year ?? 0) - 1
                    from = calendar.date(from: parts) ?? from
                }
                var last = index + (dayOfMonth == nil ? 0 : 1) + (year == nil ? 0 : 1)
                var to = add(dayOfMonth == nil ? .month : .day, 1, from)
                // "from October to December" is all of it.
                if before == "from", after == "to", let other = months.firstIndex(of: second) {
                    guard other > number else { continue }
                    return Span(from: from, to: add(.month, other - number, to), title: title(from, add(.month, other - number, to)), words: Set(index - 1...index + 2), isLoose: true)
                }
                // "in October and November"
                if dayOfMonth == nil, year == nil, after == "and", let other = months.firstIndex(of: second), other > number {
                    to = add(.month, other - number, to)
                    last = index + 2
                }
                return span(from, to, index...last, loose: dayOfMonth == nil && year == nil)
            }
        }
        return nil
    }

    private static func component(_ word: String) -> Calendar.Component? {
        switch word {
        case "day", "days": return .day
        case "week", "weeks": return .weekOfYear
        case "month", "months": return .month
        default: return nil
        }
    }

    private static func lastDay(_ weekday: Int, today: Date, calendar: Calendar) -> Date {
        let current = calendar.component(.weekday, from: today) - 1
        let back = (current - weekday + 7) % 7
        return calendar.date(byAdding: .day, value: -(back == 0 ? 7 : back), to: today) ?? today
    }
}
