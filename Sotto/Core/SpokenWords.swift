import Foundation

/// Text as a row of comparable words, so that what was said and what the
/// cleanup made of it can be laid side by side: "six pm" and "6 PM", "can't"
/// and "cannot", "twenty third" and "23rd" come out the same.
struct SpokenWord: Hashable {
    enum Kind: Hashable {
        case content, small, filler, number, negation
        /// AM or PM behind a time.
        case half
    }
    var key: String
    var kind: Kind
    /// Where it stands in the text. Several words can share one place ("can't").
    var range: Range<String.Index>
    /// Starts with a capital although no sentence starts here.
    var isName = false

    static func == (a: SpokenWord, b: SpokenWord) -> Bool { a.key == b.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

enum SpokenWords {
    // MARK: Reading

    static func read(_ text: String) -> [SpokenWord] {
        var pieces: [(text: String, range: Range<String.Index>, name: Bool)] = []
        var index = text.startIndex
        var startsSentence = true
        while index < text.endIndex {
            let character = text[index]
            guard isPart(character) else {
                if ".?!\n:".contains(character) { startsSentence = true }
                if character == "-" || character == "\u{2212}", let after = text[index...].dropFirst().first, after.isNumber,
                    index == text.startIndex || text[text.index(before: index)].isWhitespace || "$(".contains(text[text.index(before: index)]) {
                    pieces.append(("minus", index..<text.index(after: index), false))
                }
                if let sign = signs[character] {
                    let next = text.index(after: index)
                    pieces.append((sign, index..<next, false))
                }
                index = text.index(after: index)
                continue
            }
            var end = index
            while end < text.endIndex {
                let here = text[end]
                let next = text.index(after: end)
                if isPart(here) { end = next; continue }
                // "1,200", "1.5" and "don't" are one word.
                guard next < text.endIndex, end > index else { break }
                let before = text[text.index(before: end)], after = text[next]
                if here == "'" || here == "\u{2019}", before.isLetter, after.isLetter { end = next; continue }
                if here == "," || here == ".", before.isNumber, after.isNumber,
                    here == "." || isThousands(text, after: next) { end = next; continue }
                break
            }
            let word = String(text[index..<end])
            let isI = word == "I" || word.hasPrefix("I'") || word.hasPrefix("I\u{2019}")
            let capital = word.first?.isUppercase == true && !startsSentence && !isI
            for (part, range) in humps(word, from: index, in: text) { pieces.append((part, range, capital)) }
            startsSentence = false
            index = end
        }
        // "$40" is said "forty dollars".
        for index in pieces.indices.dropLast() where ["dollar", "euro", "pound"].contains(pieces[index].text)
            && pieces[index + 1].text.first?.isNumber == true && !text[pieces[index].range].allSatisfy(\.isLetter) {
            pieces.swapAt(index, index + 1)
            // "$2.5 million"
            if index + 2 < pieces.count, scales[pieces[index + 2].text.lowercased()] != nil { pieces.swapAt(index + 1, index + 2) }
        }
        var words: [Piece] = pieces.flatMap { piece in
            expand(piece.text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'"))
                .map { ($0, piece.range, piece.name) }
        }
        // "four oh four", without a comma: a zero. "Twenty four, oh well" is not one.
        for index in words.indices.dropFirst().dropLast() where words[index].text == "oh" {
            guard let before = units[words[index - 1].text], (1...9).contains(before), let after = units[words[index + 1].text], after < 10,
                text[words[index - 1].range.upperBound..<words[index + 1].range.lowerBound].allSatisfy({ $0.isLetter || $0 == " " }) else { continue }
            words[index].text = zero
        }
        return numbered(words)
    }

    private static func isPart(_ character: Character) -> Bool { character.isLetter || character.isNumber }
    private static let signs: [Character: String] = ["\u{b0}": "degrees", "<": "less", ">": "more", "%": "percent", "$": "dollar", "€": "euro", "£": "pound", "&": "and"]

    /// Three digits and no more follow a comma that groups thousands.
    private static func isThousands(_ text: String, after index: String.Index) -> Bool {
        let digits = text[index...].prefix { $0.isNumber }
        return digits.count == 3
    }

    /// "fetchUser" is "fetch user", "8mm" is "8 mm".
    private static func humps(_ word: String, from start: String.Index, in text: String) -> [(String, Range<String.Index>)] {
        var parts: [(String, Range<String.Index>)] = []
        var begin = start
        var index = start
        let end = text.index(start, offsetBy: word.count)
        while index < end {
            let next = text.index(after: index)
            if next < end {
                let (a, b) = (text[index], text[next])
                let ordinal = a.isNumber && ["st", "nd", "rd", "th"].contains(text[next..<end].lowercased())
                if (a.isLowercase && b.isUppercase) || (a.isNumber && b.isLetter && !ordinal) {
                    parts.append((String(text[begin..<next]), begin..<next))
                    begin = next
                }
            }
            index = next
        }
        parts.append((String(text[begin..<end]), begin..<end))
        return parts
    }

    private static func expand(_ word: String) -> [String] {
        if let known = shortForms[word] { return known }
        if word.hasSuffix("n't") { return [String(word.dropLast(3)), "not"] }
        for (ending, full) in [("'ll", "will"), ("'ve", "have"), ("'re", "are"), ("'m", "am"), ("'d", "would")] where word.hasSuffix(ending) {
            return [String(word.dropLast(ending.count)), full]
        }
        if word.hasSuffix("'s") {
            let stem = String(word.dropLast(2))
            return ["it", "that", "what", "who", "there", "here", "he", "she", "where", "how", "when"].contains(stem) ? [stem, "is"] : [stem]
        }
        return [word]
    }

    private static let shortForms: [String: [String]] = [
        "can't": ["can", "not"], "cannot": ["can", "not"], "won't": ["will", "not"], "shan't": ["shall", "not"], "ain't": ["is", "not"],
        "gonna": ["going", "to"], "wanna": ["want", "to"], "gotta": ["got", "to"], "kinda": ["kind", "of"], "sorta": ["sort", "of"],
        "let's": ["let", "us"], "'cause": ["because"], "cause": ["because"], "cuz": ["because"], "okay": ["ok"], "yep": ["yes"], "yeah": ["yes"],
        "bucks": ["dollar"], "someone": ["somebody"], "anyone": ["anybody"], "everyone": ["everybody"], "cents": ["cent"], "a.m": ["am"], "p.m": ["pm"],
        "till": ["until"], "alright": ["ok"], "pm": ["pm"], "mm": ["mm"], "dollars": ["dollar"], "euros": ["euro"], "pounds": ["pound"],
    ]

    // MARK: Numbers

    private static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]
    private static let ordinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10,
        "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15, "sixteenth": 16, "seventeenth": 17,
        "eighteenth": 18, "nineteenth": 19, "twentieth": 20, "thirtieth": 30,
    ]
    private static let scales: [String: Int] = ["thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000]

    private typealias Piece = (text: String, range: Range<String.Index>, name: Bool)

    /// Stands for an "oh" between two digits.
    private static let zero = "0h"

    private static func numbered(_ pieces: [Piece]) -> [SpokenWord] {
        var result: [SpokenWord] = []
        var index = 0
        while index < pieces.count {
            if let (values, used) = clock(pieces, at: index) ?? number(pieces, at: index) {
                let (first, last) = (pieces[index].range, pieces[index + used - 1].range)
                let range = min(first.lowerBound, last.lowerBound)..<max(first.upperBound, last.upperBound)
                for value in values { result.append(SpokenWord(key: value, kind: value.contains(where: \.isNumber) ? .number : value.first == "@" ? .half : .content, range: range)) }
                index += used
                continue
            }
            var piece = pieces[index]
            if piece.text == zero { piece.text = "oh" }
            result.append(SpokenWord(key: piece.text, kind: kind(piece.text), range: piece.range, isName: piece.name))
            index += 1
        }
        // The C of a degree sign.
        for index in result.indices.dropFirst() where result[index - 1].key == "degrees" && result[index - 1].range.upperBound == result[index].range.lowerBound {
            if result[index].key == "c" { result[index].key = "celsius" } else if result[index].key == "f" { result[index].key = "fahrenheit" }
        }
        // "one ninety two dot one sixty eight"
        for index in result.indices.dropFirst().dropLast().reversed() where result[index].key == "dot" && result[index - 1].kind == .number && result[index + 1].kind == .number {
            result.remove(at: index)
        }
        return result
    }

    /// "quarter past six" is 6:15, "ten to nine" is 8:50.
    private static func clock(_ pieces: [Piece], at index: Int) -> ([String], Int)? {
        guard index + 2 < pieces.count else { return nil }
        var minutes: Int
        switch pieces[index].text {
        case "quarter": minutes = 15
        case "half": minutes = 30
        default:
            guard let value = units[pieces[index].text] ?? tens[pieces[index].text] ?? Int(pieces[index].text), [5, 10, 20].contains(value) else { return nil }
            minutes = value
        }
        let way = pieces[index + 1].text
        guard way == "past" || way == "to", let hour = units[pieces[index + 2].text] ?? Int(pieces[index + 2].text), (1...12).contains(hour) else { return nil }
        if way == "past" { return (["\(hour)", "\(minutes)"], 3) }
        guard minutes != 30 else { return nil }
        minutes = 60 - minutes
        return (["\(hour == 1 ? 12 : hour - 1)", "\(minutes)"], 3)
    }

    /// The number that starts here as its keys, and how many pieces it takes.
    private static func number(_ pieces: [Piece], at start: Int) -> ([String], Int)? {
        guard start < pieces.count else { return nil }
        let first = pieces[start].text
        if let value = ordinals[first] { return (["\(value)"], 1) }
        func text(_ index: Int) -> String { index < pieces.count ? pieces[index].text : "" }

        // "minus five degrees"
        if first == "minus" || first == "negative", let (keys, used) = number(pieces, at: start + 1), used > 0, keys[0].first?.isNumber == true {
            return (["-" + keys[0]] + keys.dropFirst(), used + 1)
        }
        // "half a million", "point five"
        if first == "half", text(start + 1) == "a", let scale = scales[text(start + 2)] { return ([plain(Double(scale) / 2)], 3) }
        if first == "point", let digit = units[text(start + 1)], digit < 10 {
            var (key, used) = ("0.\(digit)", 2)
            while let more = units[text(start + used)], more < 10 { key += "\(more)"; used += 1 }
            return ([key], used)
        }

        var digits = first.replacingOccurrences(of: ",", with: "")
        for ending in ["st", "nd", "rd", "th"] where digits.hasSuffix(ending) && Int(digits.dropLast(2)) != nil { digits = String(digits.dropLast(2)) }
        var key: String, value: Double, used: Int
        if digits.first?.isNumber == true, let known = Double(digits) {
            // "0142" is not 142, and "3.0" is not 3.
            (key, value, used) = (digits, known, 1)
        } else if digits.first?.isNumber == true, digits.allSatisfy({ $0.isNumber || $0 == "." }) {
            // "192.168.1.12", "2.10.3"
            return ([digits], 1)
        } else if let one = units[first], text(start + 1) == zero, let other = units[text(start + 2)] {
            // "four oh four", "nine oh five"
            (key, value, used) = ("\(one)0\(other)", Double(one * 100 + other), 3)
        } else {
            guard let words = spelled(pieces, at: start) else { return nil }
            (key, value, used) = (plain(Double(words.value)), Double(words.value), words.used)
            // "one point five", "two point zero"
            if text(start + used) == "point", let digit = units[text(start + used + 1)], digit < 10 {
                key += "."
                used += 1
                while let digit = units[text(start + used)], digit < 10 { key += "\(digit)"; used += 1 }
                // "zero point four point three"
                let isVersion = text(start + used) == "point" && units[text(start + used + 1)].map { $0 < 10 } == true
                while text(start + used) == "point", let digit = units[text(start + used + 1)], digit < 10 { key += ".\(digit)"; used += 2 }
                if isVersion { return ([key], used) }
                value = Double(key) ?? value
            } else if (19...20).contains(words.value), let (year, more) = small(pieces, at: start + used), year >= 10 {
                // "twenty twenty six", "nineteen ninety nine"
                return (["\(words.value)\(year)"], used + more)
            }
        }
        // "two and a half", "two and a half million", "2.5 million"
        if text(start + used) == "and", text(start + used + 1) == "a", text(start + used + 2) == "half" {
            value += 0.5
            key = plain(value)
            used += 3
        }
        if let scale = scales[text(start + used)] {
            key = plain(value * Double(scale))
            used += 1
        }
        if units[text(start + used)] == nil, let cents = money(pieces, after: start + used, whole: key) {
            return ([plain(Double(cents.text) ?? 0), pieces[start + used].text], used + cents.used)
        }
        // "$12.50" and "twelve and a half dollars"
        if key.contains("."), ["dollar", "euro", "pound"].contains(text(start + used)) { key = plain(value) }
        // "ten times" and "10x"
        if text(start + used) == "x" { return ([key, "times"], used + 1) }
        // Half of the day belongs to the time: "three pm", "3 a.m."
        if value < 60 || key.count >= 3 {
            if ["am", "pm"].contains(text(start + used)) { return ([key, "@" + text(start + used)], used + 1) }
            if ["a", "p"].contains(text(start + used)), text(start + used + 1) == "m" { return ([key, "@" + text(start + used) + "m"], used + 2) }
        }
        return ([key], used)
    }

    /// A whole number in words: "forty two", "a hundred and twenty", "three thousand five hundred".
    private static func spelled(_ pieces: [Piece], at start: Int) -> (value: Int, used: Int)? {
        var (total, current, used) = (0, 0, 0)
        var last = Int.max
        loop: while start + used < pieces.count {
            let word = pieces[start + used].text
            if let value = tens[word], last > 99 { current += value; last = 10; used += 1 }
            else if let value = units[word], (last > 99 && last != 1) || (last == 10 && value > 0 && value < 10) { current += value; last = 1; used += 1 }
            else if let value = ordinals[word], used > 0, last == 10 && value < 10 || last > 99 && last != 1 { current += value; used += 1; last = 1; break loop }
            else if word == "dozen", used == 0 { return (12, 1) }
            else if word == "hundred", used > 0, current > 0, current < 100 { current *= 100; last = 100; used += 1 }
            // "a hundred and twenty", "a thousand"
            else if word == "hundred", used == 0 { current = 100; last = 100; used += 1 }
            else if let scale = scales[word], used == 0 { total = scale; last = scale; used += 1 }
            else if let scale = scales[word], used > 0, current > 0 { total += current * scale; current = 0; last = scale; used += 1 }
            else if word == "and", used > 0, last >= 100, last != Int.max, start + used + 1 < pieces.count,
                units[pieces[start + used + 1].text] != nil || tens[pieces[start + used + 1].text] != nil { used += 1 }
            else { break }
        }
        return used > 0 ? (total + current, used) : nil
    }

    /// A number under a hundred in words.
    private static func small(_ pieces: [Piece], at index: Int) -> (Int, Int)? {
        guard index < pieces.count else { return nil }
        if let value = tens[pieces[index].text] {
            if index + 1 < pieces.count, let unit = units[pieces[index + 1].text], (1...9).contains(unit) { return (value + unit, 2) }
            return (value, 1)
        }
        return units[pieces[index].text].map { ($0, 1) }
    }

    /// "... dollars and forty cents": what follows the whole amount.
    private static func money(_ pieces: [Piece], after index: Int, whole: String) -> (text: String, used: Int)? {
        guard index < pieces.count, ["dollar", "euro", "pound"].contains(pieces[index].text), !whole.contains(".") else { return nil }
        var next = index + 1
        if next < pieces.count, pieces[next].text == "and" { next += 1 }
        guard let (cents, used) = small(pieces, at: next) ?? (next < pieces.count ? Int(pieces[next].text).map { ($0, 1) } : nil), cents < 100,
            next + used < pieces.count, pieces[next + used].text == "cent" else { return nil }
        return (whole + "." + (cents < 10 ? "0" : "") + "\(cents)", next + used + 1 - index)
    }

    private static func plain(_ value: Double) -> String { value == value.rounded() ? "\(Int(value))" : "\(value)" }

    // MARK: Kinds

    static let fillers: Set<String> = ["um", "uh", "uhm", "umm", "er", "erm", "hmm", "ah", "eh", "\u{e4}hm", "\u{e4}h", "\u{f6}h", "euh", "ehm", "\u{f6}hm"]
    static let negations: Set<String> = ["not", "no", "never", "nothing", "nobody", "none", "nor", "neither", "without", "nowhere"]
    /// Words that carry no fact: grammar, and the small change of speaking.
    static let small: Set<String> = Set("""
        a an the this that these those it its he she they them him her his their theirs we us our you your i me my mine myself
        is are was were be been being am do does did done have has had having will would shall should can could may might must
        to of in on at by for from with as into onto out up down off over about than then so and or but if because while when where whether who whom
        which what how why there here also too very just like really basically actually literally honestly ok yes well oh now
        kind sort guess mean know anyway hey got get gets going all some any somebody anybody everybody much many more most such own same let
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func kind(_ word: String) -> SpokenWord.Kind {
        if negations.contains(word) { return .negation }
        if fillers.contains(word) { return .filler }
        return small.contains(word) ? .small : .content
    }

    // MARK: Likeness

    /// The word without its ending: "goes" and "going" are "go".
    static func stem(_ word: String) -> String {
        guard word.count > 3 else { return word }
        for ending in ["ingly", "edly", "ing", "ies", "ied", "ed", "es", "ly", "s", "e", "y"] where word.hasSuffix(ending) && word.count - ending.count >= 3 {
            var root = String(word.dropLast(ending.count))
            if root.count > 3, root.last == root.dropLast().last, !"ls".contains(root.last!) { root.removeLast() }
            return root
        }
        return word
    }

    /// The same word in another form, or one that sounds the same.
    static func isSame(_ a: String, _ b: String) -> Bool {
        if a == b || stem(a) == stem(b) { return true }
        if let same = homophones[a], same == homophones[b] { return true }
        return false
    }

    /// The same word in another form, or spelled another way. "contract" and
    /// "contact" look alike and are two words: neither was misspelled.
    static func alike(_ a: String, _ b: String) -> Bool {
        if isSame(a, b) { return true }
        guard min(a.count, b.count) >= 5, a.first == b.first else { return false }
        func british(_ word: String) -> String {
            [("our", "or"), ("ise", "ize"), ("isi", "izi"), ("yse", "yze"), ("tre", "ter"), ("ence", "ense")].reduce(word) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        }
        if stem(british(a)) != stem(british(b)), English.isPlainAnywhere(a), English.isPlainAnywhere(b) { return false }
        return VocabularyText.similarity(a, b) >= (min(a.count, b.count) >= 7 ? 0.75 : 0.8)
    }

    private static let homophones: [String: Int] = {
        let groups = ["their there they", "your you", "to too two", "whether weather", "its it", "then than", "lose loose", "affect effect", "write right rite wrote written",
            "hear here", "buy by bye", "new knew", "past passed", "peace piece", "week weak", "wear where", "wait weight", "brake break broke broken", "site sight cite",
            "principal principle", "accept except", "sent cent send", "made make", "ran run", "went go goes", "bought buy", "sync sink", "repo rebo",
            // Forms that no rule about endings knows. The last sound is easily not heard: "I build it yesterday".
            "build built", "spend spent", "choose chose chosen", "drive drove driven", "begin began begun", "drink drank drunk", "throw threw thrown", "strike struck",
            "stick stuck", "swing swung", "shrink shrank shrunk", "freeze froze frozen", "speak spoke spoken", "steal stole stolen", "arise arose arisen", "awake awoke",
            "give gives given", "take takes taken", "show shows shown", "know knows known", "grow grows grown", "woman women"]
        var map: [String: Int] = [:]
        for (index, group) in groups.enumerated() { for word in group.split(separator: " ") where map[String(word)] == nil { map[String(word)] = index } }
        return map
    }()

    // MARK: Side by side

    /// The longest run of words both have in common, as pairs of places.
    static func aligned(_ a: [SpokenWord], _ b: [SpokenWord]) -> [(Int, Int)] {
        // What is equal at both ends needs no table.
        var head = 0
        while head < a.count, head < b.count, a[head].key == b[head].key { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail].key == b[b.count - 1 - tail].key { tail += 1 }
        let (n, m) = (a.count - head - tail, b.count - head - tail)
        var pairs = (0..<head).map { ($0, $0) }
        if n > 0, m > 0 {
            var table = [Int32](repeating: 0, count: (n + 1) * (m + 1))
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    let (x, y) = (a[head + i], b[head + j])
                    // Content words decide, small words only break ties.
                    let worth: Int32 = x.key != y.key ? 0 : x.kind == .small || x.kind == .filler ? 2 : 5
                    var best = max(table[(i + 1) * (m + 1) + j], table[i * (m + 1) + j + 1])
                    if worth > 0 { best = max(best, table[(i + 1) * (m + 1) + j + 1] + worth) }
                    table[i * (m + 1) + j] = best
                }
            }
            var (i, j) = (0, 0)
            while i < n, j < m {
                let here = table[i * (m + 1) + j]
                // Later matches are preferred: of "at nine at ten" the second "at" stays.
                if here == table[(i + 1) * (m + 1) + j] { i += 1 }
                else if here == table[i * (m + 1) + j + 1] { j += 1 }
                else { pairs.append((head + i, head + j)); i += 1; j += 1 }
            }
        }
        pairs += (0..<tail).map { (a.count - tail + $0, b.count - tail + $0) }
        return pairs
    }
}
