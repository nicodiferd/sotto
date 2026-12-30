import Foundation

/// By when, for a row of the list. Only a day that was said, and only when
/// there is one it can mean: no day is better than a wrong one.
enum TaskDay {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    /// "Mark 5" is nobody's March.
    private static let names = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"

    /// The day as `TodoDay.key`, worked out from the day it was said on.
    static func read(_ text: String, on date: Date, _ calendar: Calendar = .current) -> String? {
        // "by Friday (Jan 1)", as the notes write it themselves.
        let brackets = places(#"\((Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) (\d{1,2})\)"#, in: text)
        if !brackets.isEmpty {
            guard brackets.count == 1, let one = brackets.first else { return nil }
            // "Tomorrow's agenda", "the numbers from today": the day of something else.
            let before = words(one.before).dropLast()
            guard !one.after.hasPrefix("'s"), !one.after.hasPrefix("\u{2019}s"), !(before.last.map(others.contains) ?? false) else { return nil }
            return next(month: one.groups[1], day: one.groups[2], on: date, calendar)
        }
        let named = places(#"\b(\#(names))\.? (\d{1,2})(?:st|nd|rd|th)?\b(?![:.]\d)"#, in: text).map { ($0, $0.groups[1], $0.groups[2], false) }
            + places(#"\b(\d{1,2})(?:st|nd|rd|th)?(?: of)? (\#(names))\b"#, in: text).map { ($0, $0.groups[2], $0.groups[1], true) }
        if !named.isEmpty {
            guard named.count == 1, let (place, month, day, isDayFirst) = named.first, isWhen(place, mayHaveThe: isDayFirst) else { return nil }
            return next(month: month, day: day, on: date, calendar)
        }
        // "By the 9th": the next one there is.
        let number = places(#"\b(?:by|before|until|on|due) the (\d{1,2})(?:st|nd|rd|th)(?=$|[.,;!?)]| at | in the )"#, in: text)
        if !number.isEmpty {
            guard number.count == 1, let day = Int(number[0].groups[1]) else { return nil }
            let today = calendar.dateComponents([.year, .month, .day], from: date)
            guard let year = today.year, let month = today.month, let now = today.day else { return nil }
            let ahead = day >= now ? month : month + 1
            return key(year: ahead > 12 ? year + 1 : year, month: ahead > 12 ? 1 : ahead, day: day)
        }
        let dated = NotesDates.dated(text, on: date, calendar: calendar)
        return dated == text ? nil : read(dated, on: date, calendar)
    }

    /// In front of a day that is not when the task is for.
    private static let others: Set<String> = ["from", "since", "of", "dated", "after", "for", "about", "with", "between", "to", "last", "the", "a", "this", "that", "our", "my", "your", "than", "and"]
    private static let untils: Set<String> = ["by", "before", "until", "till", "on", "due", "eod"]
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// "By January 5", or at the end of the task. Not "the invoice from January
    /// 5", nor "the January 5 release plan".
    private static func isWhen(_ place: Place, mayHaveThe: Bool) -> Bool {
        var before = words(place.before)
        // "By Tuesday, January 5", "by the 5th of January"
        if let last = before.last, weekdays.contains(last) { before.removeLast() }
        if mayHaveThe, before.last == "the" { before.removeLast() }
        guard let last = before.last else { return true }
        if untils.contains(last) { return true }
        return !others.contains(last) && isOver(place.after)
    }

    /// Nothing comes behind the day but a time.
    private static func isOver(_ after: String) -> Bool {
        after.range(of: #"^\s*($|[.,;!?)]|(at|in the|around|morning|noon|afternoon|evening|night|\d{4})\b)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// In the owner's own field "on Friday" is no guess: it is their task and
    /// their day. Said on a Friday, Friday is today.
    static func typed(_ text: String, on date: Date, _ calendar: Calendar = .current, isDayFirst: Bool = startsWithDay) -> String? {
        if let day = read(text, on: date, calendar) { return day }
        let slashes = places(#"(?<![\d/])(\d{1,2})/(\d{1,2})(?![\d/])"#, in: text)
        if slashes.count == 1, let one = slashes.first, isWhen(one, mayHaveThe: false), !["24/7", "1/2", "1/3", "1/4", "2/3", "3/4"].contains(one.groups[0]) || untils.contains(words(one.before).last ?? "") {
            let (first, second) = (Int(one.groups[1]) ?? 0, one.groups[2])
            let (month, day) = isDayFirst ? (Int(second) ?? 0, String(first)) : (first, second)
            guard (1...12).contains(month) else { return nil }
            return next(month: months[month - 1], day: day, on: date, calendar)
        }
        let days = places(#"\b(\#(weekdays.joined(separator: "|")))s?\b"#, in: text)
        guard days.count == 1, let one = days.first, one.groups[0].lowercased() == one.groups[1].lowercased(), let index = weekdays.firstIndex(of: one.groups[1].lowercased()) else { return nil }
        var before = words(one.before)
        if before.last == "this" { before.removeLast() }
        let last = before.last ?? ""
        guard !["last", "next", "past", "every", "each", "a", "the", "from", "since", "of", "our", "my", "your", "than"].contains(last) else { return nil }
        // "Send Friday report" is the report of a Friday.
        guard last.isEmpty || untils.contains(last) || isOver(one.after)
            || one.after.range(of: #"^ (with|to|by|before|after|for|about|and|or|from|if|because)\b"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        let ahead = (index + 1 - calendar.component(.weekday, from: date) + 7) % 7
        return calendar.date(byAdding: .day, value: ahead, to: date).map { TodoDay.key($0, calendar) }
    }

    /// Whether this Mac writes the 5th of January as 5/1.
    static var startsWithDay: Bool { DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: .current)?.first == "d" }

    private static func words(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "\u{2019}" }.map(String.init) }

    /// The first such day that is not over: a meeting in December speaks of next January.
    private static func next(month: String, day: String, on date: Date, _ calendar: Calendar) -> String? {
        guard let month = months.firstIndex(of: String(month.lowercased().prefix(3))).map({ $0 + 1 }), let day = Int(day) else { return nil }
        let today = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = today.year, let nowMonth = today.month, let nowDay = today.day else { return nil }
        let isNext = (month, day) < (nowMonth, nowDay)
        // "The invoice from November 3" lies behind, and is no day in eleven months.
        guard !isNext || (month + 12 - nowMonth) <= 9 else { return nil }
        return key(year: isNext ? year + 1 : year, month: month, day: day)
    }

    private static func key(year: Int, month: Int, day: Int) -> String? {
        let calendar = Calendar(identifier: .gregorian)
        let parts = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: parts), calendar.component(.day, from: date) == day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private struct Place {
        /// The whole match comes first.
        var groups: [String]
        var before: String
        var after: String
    }

    private static func places(_ pattern: String, in text: String) -> [Place] {
        guard let find = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return find.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let whole = Range(match.range, in: text) else { return nil }
            return Place(
                groups: (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" },
                before: String(text[..<whole.lowerBound]), after: String(text[whole.upperBound...]))
        }
    }
}
