import Foundation

/// One sentence of an answer, with the lines that say it.
struct AskStatement: Identifiable, Equatable {
    var id: Int
    var text: String
    var sources: [SearchHit]
    /// Rests on someone whose name is not known.
    var isUnnamed = false
    /// Rests only on the notes, which a model wrote.
    var isFromNotes = false
    /// Says something is open because someone asked it in the meeting. The
    /// answer may have come a little later, which a small model misses.
    var isMaybeSettled = false
}

/// Reads what the model wrote and lets through only what the lines say. The
/// model is not trusted: a statement without a real source, about the wrong
/// person or with a number nobody said is thrown away.
enum AskCheck {
    enum Refusal: String { case noSource, wrongPerson, wrongNumber, notSaid }

    /// A row such as "- Dana: twelve dollars per seat [4][9]". nil when it is not a statement.
    static func parse(_ row: String) -> (text: String, numbers: [Int])? {
        var numbers: [Int] = []
        var text = ""
        var rest = Substring(row)
        while let open = rest.firstIndex(of: "[") {
            text += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "]") else {
                rest = rest[open...].dropFirst()
                continue
            }
            let inside = rest[rest.index(after: open)..<close]
            let found = inside.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            // "[4]", "[4, 9]" and "[line 4]", but not other text in brackets.
            if !found.isEmpty, inside.allSatisfy({ $0.isNumber || " ,;".contains($0) }) || inside.lowercased().hasPrefix("line") {
                numbers += found
            } else {
                text += inside
            }
            rest = rest[rest.index(after: close)...]
        }
        text += rest
        text = text.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        while let first = text.first, "-*\u{2022}".contains(first) { text = text.dropFirst().trimmingCharacters(in: .whitespaces) }
        text = text.replacingOccurrences(of: #"\s+([.,;:!?])"#, with: "$1", options: .regularExpression)
        // "..., as stated in line" once its number is taken out.
        text = text.replacingOccurrences(
            of: #",?\s*\(?(as |which was )?(stated|mentioned|noted|said|shown|recorded|seen)?\s*(in|on|by|from|see) lines?( and| or|,)*\s*\)?(?=[.;]?$)"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "()", with: "").trimmingCharacters(in: .whitespaces)
        while text.hasSuffix(" .") || text.hasSuffix("..") { text.removeLast() }
        guard text.contains(where: \.isLetter) else { return nil }
        return (text, numbers.reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
    }

    /// Whether the model says the lines do not answer the question.
    static func isNothing(_ row: String) -> Bool {
        let plain = SearchText.tokens(row).map(\.text)
        return plain == ["none"] || plain == ["not", "found"] || plain.isEmpty
    }

    static func check(
        _ text: String, _ numbers: [Int], _ evidence: AskEvidence, _ question: MeetingQuestion,
        people: [MeetingQuestion.Person], me: String = "", id: Int = 0
    ) -> Result<AskStatement, Rejected> {
        let cited = numbers.compactMap(evidence.line)
        let text = withoutBorrowedYear(text, cited)
        guard !cited.isEmpty else { return .failure(.init(reason: .noSource)) }
        let meKey = SearchText.nameKey(SearchItem.me)
        let own = SearchText.nameKey(me)
        func key(_ line: AskEvidence.Line) -> String? { line.hit.speaker.map(SearchText.nameKey) }

        // A question about what one person said is answered by their own lines.
        if let speaker = question.speaker {
            let fits = cited.contains { key($0) == speaker.key || (key($0) == nil && AskEvidence.names($0.text, speaker)) }
            guard fits else { return .failure(.init(reason: .wrongPerson)) }
        }
        let words = SearchText.tokens(text).filter { !$0.joined }.map(\.text)
        var speakers = Set<String>()
        for person in people {
            let parts = SearchText.tokens(person.name).filter { !$0.joined }.map(\.text)
            guard let first = parts.first, let at = words.firstIndex(of: first) else { continue }
            let own = cited.contains { key($0) == person.key }
            let named = cited.contains { AskEvidence.names($0.text, person) }
            // "Dana said ..." or "Dana: ..." needs a line Dana said. Being talked about needs to be named.
            let after = words[(at + parts.count <= words.count ? at + parts.count : words.count)...].prefix(2)
            let claims = after.contains(where: MeetingQuestion.speech.contains) || text.range(of: "\(person.name):") != nil
            if claims {
                let byNotes = cited.allSatisfy { key($0) == nil } && named
                guard own || byNotes else { return .failure(.init(reason: .wrongPerson)) }
            } else if !own, !named {
                return .failure(.init(reason: .wrongPerson))
            }
            speakers.formUnion(parts)
        }
        if !own.isEmpty, own != meKey, words.contains(own), !cited.contains(where: { key($0) == meKey || SearchText.tokens($0.text).contains { $0.text == own } }) {
            return .failure(.init(reason: .wrongPerson))
        }
        speakers.formUnion([own, meKey])

        // Every number has to come from the lines or the dates of their meetings.
        let calendar = Calendar.current
        var said = Set<Int>()
        var saidWords: [String] = []
        for line in cited {
            said.formUnion(numberValues(in: line.text))
            said.formUnion(numberValues(in: line.hit.title))
            // "Speaker 1" is a name, not a number.
            said.formUnion(numberValues(in: line.hit.speaker ?? ""))
            // The day and year of the meeting count only next to its month.
            let date = calendar.dateComponents([.day, .month, .year], from: line.hit.date)
            if let month = date.month, words.contains(months[month - 1]) || words.contains(String(months[month - 1].prefix(3))) {
                said.formUnion([date.day ?? 0, date.year ?? 0])
            }
            saidWords += SearchText.tokens(line.text).map(\.text)
            saidWords += SearchText.tokens(line.hit.date.formatted(.dateTime.month(.wide).weekday(.wide))).map(\.text)
        }
        guard numberValues(in: text).isSubset(of: said) else { return .failure(.init(reason: .wrongNumber)) }

        // And most of its other words have to be in there too, in some form.
        let telling = words.filter {
            $0.count >= 3 && !MeetingQuestion.idle.contains($0) && !MeetingQuestion.speech.contains($0) && !MeetingQuestion.decisionWords.contains($0)
                && !speakers.contains($0) && !reporting.contains($0) && value(of: $0) == nil && $0.contains(where: \.isLetter)
        }
        func share(_ words: [String], in lines: [String]) -> Double {
            words.isEmpty ? 1 : Double(words.filter { word in lines.contains { alike(word, $0) } }.count) / Double(words.count)
        }
        let titles = cited.flatMap { SearchText.tokens($0.hit.title).map(\.text) }
        guard share(telling, in: saidWords + titles) >= 0.4 else { return .failure(.init(reason: .notSaid)) }
        // Repeating the question proves nothing. What the statement adds to it
        // is the answer, and that has to come from the lines, not the title.
        let added = telling.filter { word in !question.topic.contains { alike(word, $0) } }
        guard share(added, in: saidWords) >= 0.5 else { return .failure(.init(reason: .notSaid)) }
        // Nothing added, not even a number or a name: "the move was cancelled"
        // when asked whether it was. Its words have to be in the lines too.
        if added.isEmpty, speakers.isDisjoint(with: words), numberValues(in: text).isEmpty, share(telling, in: saidWords) < 1 { return .failure(.init(reason: .notSaid)) }

        return .success(
            AskStatement(
                id: id, text: text, sources: cited.map(\.hit), isUnnamed: cited.contains(where: \.isUnnamed),
                isFromNotes: cited.allSatisfy { $0.hit.field == .note },
                isMaybeSettled: question.wish == .open && !cited.contains { $0.section?.lowercased() == "open questions" }))
    }

    /// The same, and when the model gave no line or the wrong one, looks for the
    /// line itself. What it finds has to pass every check a cited line does.
    static func checkOrLink(
        _ text: String, _ numbers: [Int], _ evidence: AskEvidence, _ question: MeetingQuestion,
        people: [MeetingQuestion.Person], me: String = "", id: Int = 0
    ) -> Result<AskStatement, Rejected> {
        let first = check(text, numbers, evidence, question, people: people, me: me, id: id)
        guard case .failure = first else { return first }
        let words = Set(SearchText.tokens(text).map(\.text).filter { $0.count >= 3 && !MeetingQuestion.idle.contains($0) })
        let values = numberValues(in: text)
        guard words.count >= 2 else { return first }
        let ranked = evidence.lines.map { line -> (line: AskEvidence.Line, score: Int) in
            let said = SearchText.tokens(line.text + " " + (line.hit.speaker ?? "")).map(\.text)
            let shared = words.filter { word in said.contains { alike(word, $0) } }.count
            return (line, shared + 2 * values.intersection(numberValues(in: line.text)).count)
        }
        .filter { $0.score >= 2 }
        .sorted { ($0.score, $1.line.number) > ($1.score, $0.line.number) }
        .prefix(4).map(\.line.number)
        for tries in [ranked.prefix(1), ranked.prefix(2), ranked.prefix(3)] where !tries.isEmpty {
            let linked = check(text, tries.sorted(), evidence, question, people: people, me: me, id: id)
            if case .success = linked { return linked }
        }
        return first
    }

    /// The same thing said again in other words, from the same lines.
    static func repeats(_ statement: AskStatement, _ earlier: AskStatement) -> Bool {
        if statement.text == earlier.text { return true }
        guard Set(statement.sources.map(\.id)).isSubset(of: earlier.sources.map(\.id)),
            numberValues(in: statement.text).isSubset(of: numberValues(in: earlier.text))
        else { return false }
        func words(_ text: String) -> [String] {
            SearchText.tokens(text).map(\.text).filter { $0.count >= 3 && !MeetingQuestion.idle.contains($0) }
        }
        let (new, old) = (words(statement.text), words(earlier.text))
        return Double(new.filter { word in old.contains { alike(word, $0) } }.count) >= Double(new.count) * 0.7
    }

    struct Rejected: Error, Equatable { var reason: Refusal }

    private static let reporting: Set<String> = [
        "team", "group", "currently", "because", "due", "later", "earlier", "initially", "originally", "first", "changed", "change",
        "remains", "noted", "stated", "according", "speaker", "however", "while", "after", "before", "per", "since", "instead",
        "discussed", "discussion", "confirmed", "believes", "date", "notes", "plan", "planned", "plans",
    ]

    private static let months = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]

    /// "From February", said in December 2026, is not February 2026. A year the
    /// model put next to a month is taken out unless it is the meeting's own
    /// date or was said.
    static func withoutBorrowedYear(_ text: String, _ cited: [AskEvidence.Line]) -> String {
        let pattern = "\\b(\(months.joined(separator: "|"))|\(months.map { String($0.prefix(3)) }.joined(separator: "|")))\\.?(\\s+\\d{1,2}(?:st|nd|rd|th)?)?,?\\s+((?:19|20)\\d\\d)\\b"
        guard let dates = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        var result = text
        for match in dates.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let monthRange = Range(match.range(at: 1), in: text), let yearRange = Range(match.range(at: 3), in: text),
                let month = months.firstIndex(where: { $0.hasPrefix(text[monthRange].lowercased().prefix(3)) }), let year = Int(text[yearRange])
            else { continue }
            let day = Range(match.range(at: 2), in: text).flatMap { Int(text[$0].filter(\.isNumber)) }
            let isMeeting = cited.contains { line in
                let date = Calendar.current.dateComponents([.day, .month, .year], from: line.hit.date)
                return date.month == month + 1 && date.year == year && (day == nil || date.day == day)
            }
            if isMeeting || cited.contains(where: { numberValues(in: $0.text).contains(year) }) { continue }
            let end = Range(match.range(at: 2), in: text)?.upperBound ?? monthRange.upperBound
            result.removeSubrange(end..<yearRange.upperBound)
        }
        return result
    }

    /// "launches" and "launch", "cheaper" and "cheap", "expired" and "expiry".
    static func alike(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let shared = zip(a, b).prefix { $0 == $1 }.count
        let shorter = min(a.count, b.count)
        return shared >= 4 && shared >= shorter - 2 || (shared == 3 && shorter == 3 && max(a.count, b.count) <= 5)
    }

    // MARK: Numbers

    private static let ones = [
        "zero": 0, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11,
        "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10, "eleventh": 11,
        "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15, "sixteenth": 16, "seventeenth": 17, "eighteenth": 18,
        "nineteenth": 19,
    ]
    private static let tens = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        "twentieth": 20, "thirtieth": 30, "fortieth": 40, "fiftieth": 50,
    ]
    private static let scales = ["hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000]

    private static func value(of word: String) -> Int? { ones[word] ?? tens[word] ?? scales[word] }

    /// Every number in the text, written in digits or in words: "forty five
    /// thousand", "45,000" and "45k" are the same. "One" and "first" are too
    /// common as ordinary words to count.
    static func numberValues(in text: String) -> Set<Int> {
        var found = Set<Int>()
        var total = 0
        var current = 0
        var isOpen = false
        var lastWasTens = false
        func close() {
            if isOpen { found.insert(total + current) }
            (total, current, isOpen, lastWasTens) = (0, 0, false, false)
        }
        let tokens = SearchText.tokens(text)
        // "1,000" is read as 1000, not as 1 and 000.
        let covered = tokens.filter { $0.joined && $0.text.allSatisfy(\.isNumber) }
        for token in tokens {
            if !token.joined, covered.contains(where: { $0.start <= token.start && token.end <= $0.end }) { continue }
            if token.joined, !token.text.allSatisfy(\.isNumber) { continue }
            var word = token.text
            if let scale = scales[word] {
                if isOpen {
                    current = max(1, current) * scale
                    if scale >= 1_000 { (total, current) = (total + current, 0) }
                } else if scale == 100 || scale == 1_000 {
                    (current, isOpen) = (scale, true)
                }
                lastWasTens = false
            } else if let ten = tens[word] {
                if isOpen, current % 100 != 0 { close() }
                (current, isOpen, lastWasTens) = (current + ten, true, true)
                if word.hasSuffix("th") { close() }
            } else if let one = ones[word] {
                if isOpen, !(lastWasTens && one < 10), current % 100 != 0 { close() }
                (current, isOpen, lastWasTens) = (current + one, true, false)
                if word.hasSuffix("th") || word == "third" { close() }
            } else if word == "one", isOpen {
                (current, lastWasTens) = (current + 1, false)
            } else if word == "and", isOpen, current >= 100 || total > 0 {
                continue
            } else {
                for ending in ["st", "nd", "rd", "th"] where word.hasSuffix(ending) && word.dropLast(2).allSatisfy(\.isNumber) { word = String(word.dropLast(2)) }
                if word.hasSuffix("k"), let number = Int(word.dropLast()) {
                    close()
                    found.insert(number * 1_000)
                } else if word.count <= 12, let number = Int(word) {
                    close()
                    (current, isOpen) = (number, true)
                } else {
                    close()
                }
            }
        }
        close()
        return found
    }
}
