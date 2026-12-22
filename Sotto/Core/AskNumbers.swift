import Foundation

/// Numbers as people say and write them. "Forty five thousand", "45,000" and
/// "45k" are the same amount.
enum AskNumbers {
    struct Amount: Hashable {
        var value: Int
        /// "percent", "dollar", "week"... when one follows. Fifteen dollars are not fifteen percent.
        var unit: String?
        /// "Per year", "a month": what it is counted by.
        var per: String?
    }

    private static let ones = [
        "zero": 0, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11,
        "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    private static let ordinals = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10,
        "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15, "sixteenth": 16, "seventeenth": 17,
        "eighteenth": 18, "nineteenth": 19, "twentieth": 20, "thirtieth": 30, "fortieth": 40, "fiftieth": 50,
    ]
    private static let tens = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]
    private static let scales = ["hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000]
    private static let units = [
        "percent": "percent", "percentage": "percent", "dollar": "dollar", "dollars": "dollar", "bucks": "dollar", "usd": "dollar",
        "euro": "euro", "euros": "euro", "pound": "pound", "pounds": "pound", "day": "day", "days": "day", "week": "week",
        "weeks": "week", "month": "month", "months": "month", "year": "year", "years": "year", "hour": "hour", "hours": "hour",
        "minute": "minute", "minutes": "minute",
    ]

    static func isUnit(_ word: String) -> Bool { units[word] != nil }

    static func isNumberWord(_ word: String) -> Bool {
        word == "one" || ones[word] != nil || ordinals[word] != nil || tens[word] != nil || scales[word] != nil
            || word.first?.isNumber == true
    }

    /// Every amount in the text. `all` also counts "one", "first" and "a couple",
    /// which are mostly ordinary words: right for what was said, where more can
    /// be allowed, and too strict for what is claimed.
    static func amounts(in text: String, all: Bool = false) -> [Amount] {
        let tokens = SearchText.tokens(text)
        let utf8 = Array(text.utf8)
        let joined = tokens.filter { $0.joined && $0.text.allSatisfy(\.isNumber) }
        var words: [(text: String, start: Int, end: Int)] = []
        for token in tokens where !token.joined {
            // "1,000" is read as 1000, not as 1 and 000.
            if let whole = joined.first(where: { $0.start <= token.start && token.end <= $0.end }) {
                if whole.start == token.start { words.append((whole.text, whole.start, whole.end)) }
            } else {
                words.append((token.text, token.start, token.end))
            }
        }

        var found: [Amount] = []
        var at = 0
        /// What was read just before, for "twenty twenty seven" and "half past three".
        var before: (value: Int, end: Int)?

        func unit(after index: Int, start: Int, end: Int) -> String? {
            if end < utf8.count, utf8[end] == 0x25 { return "percent" }
            if start > 0, utf8[start - 1] == 0x24 { return "dollar" }
            if start > 1, utf8[start - 2] == 0xC2, utf8[start - 1] == 0xA3 { return "pound" }
            let next = String(decoding: utf8[end..<min(utf8.count, end + 4)], as: UTF8.self)
            let previous = String(decoding: utf8[max(0, start - 4)..<start], as: UTF8.self)
            if next.trimmingCharacters(in: .whitespaces).hasPrefix("\u{20AC}") || previous.trimmingCharacters(in: .whitespaces).hasSuffix("\u{20AC}") { return "euro" }
            return index < words.count ? units[words[index].text] : nil
        }

        while at < words.count {
            guard let (value, length) = read(words.map(\.text), at, all: all) else {
                if all, words[at].text == "couple" { found.append(Amount(value: 2, unit: unit(after: at + 2, start: 0, end: 0))) }
                if all, words[at].text == "half", at + 1 < words.count, words[at + 1].text == "past" { found.append(Amount(value: 30, unit: nil)) }
                before = nil
                at += 1
                continue
            }
            let (start, end) = (words[at].start, words[at + length - 1].end)
            let kind = unit(after: at + length, start: start, end: end)
            // "Twelve dollars per year", "forty dollars a month"
            var next = at + length + (kind != nil && at + length < words.count && units[words[at + length].text] != nil ? 1 : 0)
            // "Per seat per month": only the time matters, whatever the order.
            var per: String?
            while per == nil, next + 1 < words.count, ["per", "a", "each", "every"].contains(words[next].text) {
                if let time = units[words[next + 1].text], !["percent", "dollar", "euro", "pound"].contains(time) { per = time }
                next += 2
            }
            found.append(Amount(value: value, unit: kind, per: per))
            // "Twenty twenty seven" is also a year.
            if all, let before, before.end == at, (19...20).contains(before.value), (10...99).contains(value) {
                found.append(Amount(value: before.value * 100 + value, unit: nil))
            }
            at += length
            before = (value, at)
        }
        return found
    }

    static func values(in text: String, all: Bool = false) -> Set<Int> { Set(amounts(in: text, all: all).map(\.value)) }

    /// The number that starts here and how many words it takes. Numbers too
    /// large to hold are not numbers anyone means.
    private static func read(_ words: [String], _ start: Int, all: Bool) -> (value: Int, length: Int)? {
        var total = 0
        var current = 0
        var at = start
        var length = 0
        var lastTens = false
        /// "45k and two hundred" is two amounts; only a scale goes on after digits.
        var isDigits = false
        func times(_ a: Int, _ b: Int) -> Int? {
            let (value, overflow) = a.multipliedReportingOverflow(by: b)
            return overflow || value > 1_000_000_000_000_000 ? nil : value
        }
        loop: while at < words.count {
            let word = words[at]
            let isFirst = at == start
            if let scale = scales[word] {
                guard let value = times(max(1, current), scale) else { return nil }
                if scale >= 1_000 {
                    guard total <= 1_000_000_000_000_000 else { return nil }
                    (total, current) = (total + value, 0)
                } else {
                    current = value
                }
                lastTens = false
            } else if let ten = tens[word] {
                guard isFirst || (current % 100 == 0 && !isDigits) else { break }
                (current, lastTens) = (current + ten, true)
            } else if let one = ones[word] {
                guard isFirst || (current % 100 == 0 && !isDigits) || (lastTens && one < 10) else { break }
                (current, lastTens) = (current + one, false)
            } else if word == "one" {
                let next = at + 1 < words.count ? words[at + 1] : ""
                guard all || !isFirst || scales[next] != nil || units[next] != nil else { break }
                guard isFirst || (current % 100 == 0 && !isDigits) || lastTens else { break }
                (current, lastTens) = (current + 1, false)
            } else if let ordinal = ordinals[word] {
                // "Twenty first" is 21, "first" alone is mostly just a word.
                guard isFirst ? all || ordinal > 2 : lastTens && ordinal < 10 || (current >= 100 && current % 100 == 0 && !isDigits) else { break }
                current += ordinal
                (at, length) = (at + 1, at + 1 - start)
                break loop
            } else if word == "and", !isFirst, !isDigits, current >= 100 || total > 0, at + 1 < words.count,
                ones[words[at + 1]] != nil || tens[words[at + 1]] != nil || words[at + 1] == "one"
            {
                at += 1
                continue
            } else if isFirst, let value = digits(word) {
                current = value
                // "45 thousand"
                (lastTens, isDigits) = (false, true)
            } else {
                break
            }
            at += 1
            length = at - start
        }
        return length == 0 ? nil : (total + current, length)
    }

    /// "45", "45k", "14th".
    private static func digits(_ word: String) -> Int? {
        var word = word
        for ending in ["st", "nd", "rd", "th"] where word.hasSuffix(ending) { word = String(word.dropLast(2)) }
        var scale = 1
        if word.hasSuffix("k") { (word, scale) = (String(word.dropLast()), 1_000) }
        if word.hasSuffix("m") { (word, scale) = (String(word.dropLast()), 1_000_000) }
        guard !word.isEmpty, word.count <= 12, word.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let value = Int(word) else { return nil }
        return value * scale
    }
}
