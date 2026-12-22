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

    // MARK: Checking

    /// Someone a statement may be about, and how the statement names them.
    private struct Mention {
        var range: Range<Int>
        /// More than one when only a first name was written and two people share it.
        var people: [MeetingQuestion.Person]
        /// "Dana said ...", "Dana: ...", "according to Dana".
        var isCredited: Bool
        /// "Dana will ...": what Dana does, not just someone who comes up.
        var acts: Bool
    }

    static func check(
        _ text: String, _ numbers: [Int], _ evidence: AskEvidence, _ question: MeetingQuestion,
        people: [MeetingQuestion.Person], me: String = "", id: Int = 0
    ) -> Result<AskStatement, Rejected> {
        func refuse(_ reason: Refusal) -> Result<AskStatement, Rejected> { .failure(.init(reason: reason)) }
        let cited = numbers.compactMap(evidence.line)
        guard !cited.isEmpty else { return refuse(.noSource) }
        let text = withoutBorrowedYear(text, cited)
        let tokens = SearchText.tokens(text).filter { !$0.joined }
        let words = tokens.map(\.text)

        // A question about what someone said is answered by their own lines.
        if !question.speakers.isEmpty {
            let fits = cited.contains { line in
                question.speakers.contains { key(line) == $0.key || (key(line) == nil && isOwner($0, of: line.text)) }
            }
            guard fits else { return refuse(.wrongPerson) }
        }

        // Who it names. A voice without a name counts as a person of its own.
        let meKey = SearchText.nameKey(SearchItem.me)
        var everyone = people
        if !me.isEmpty { everyone.append(.init(key: meKey, name: me)) }
        for line in evidence.lines where line.isUnnamed {
            if let name = line.hit.speaker, !everyone.contains(where: { $0.name == name }) {
                everyone.append(.init(key: SearchText.nameKey(name), name: name))
            }
        }
        let mentions = mentions(tokens, text, everyone, ordinary: question.ordinaryNames, meKey: meKey)
        var named = Set<Int>()
        for mention in mentions {
            named.formUnion(mention.range)
            guard mention.people.contains(where: { fits($0, mention, cited, words) }) else { return refuse(.wrongPerson) }
        }
        // "Omar said ..." about somebody no line knows.
        for index in words.indices.dropLast() where !named.contains(index) && MeetingQuestion.speech.contains(words[index + 1]) {
            let isName = String(decoding: Array(text.utf8)[tokens[index].start..<tokens[index].end], as: UTF8.self).first?.isUppercase ?? false
            if isName, !subjects.contains(words[index]), !cited.contains(where: { tells(words[index], $0.text) }) { return refuse(.wrongPerson) }
        }

        // Each part is held against the lines of whoever it credits.
        let credits = mentions.filter(\.isCredited)
        var parts: [(words: Range<Int>, lines: [AskEvidence.Line])] = []
        if credits.isEmpty {
            parts = [(0..<words.count, cited)]
        } else {
            for (index, credit) in credits.enumerated() {
                let start = index == 0 ? 0 : credit.range.lowerBound
                let end = index + 1 < credits.count ? credits[index + 1].range.lowerBound : words.count
                let own = cited.filter { line in
                    credit.people.contains { key(line) == $0.key || (key(line) == nil && isOwner($0, of: line.text)) }
                }
                parts.append((start..<end, own.isEmpty ? cited : own))
            }
        }
        var telling = 0
        for part in parts {
            guard let first = part.words.first, let last = part.words.last else { continue }
            let utf8 = Array(text.utf8)
            let piece = String(decoding: utf8[tokens[first].start..<(last + 1 < tokens.count ? tokens[last + 1].start : utf8.count)], as: UTF8.self)
            if let reason = compare(piece, part.lines, cited, question, skip: Set(part.words.filter(named.contains).map { words[$0] }), telling: &telling) {
                return refuse(reason)
            }
        }
        // "Yes" and "That is right" say nothing that could be checked.
        guard telling > 0 || !mentions.isEmpty && !AskNumbers.values(in: text).isEmpty else { return refuse(.notSaid) }

        return .success(
            AskStatement(
                id: id, text: text, sources: cited.map(\.hit), isUnnamed: cited.contains(where: \.isUnnamed),
                isFromNotes: cited.allSatisfy { $0.hit.field == .note },
                isMaybeSettled: question.wish == .open && !cited.contains { $0.section?.lowercased() == "open questions" }))
    }

    /// What is wrong with one part of a statement, or nil.
    private static func compare(
        _ piece: String, _ lines: [AskEvidence.Line], _ cited: [AskEvidence.Line], _ question: MeetingQuestion, skip: Set<String>,
        telling count: inout Int
    ) -> Refusal? {
        let words = SearchText.tokens(piece).filter { !$0.joined }.map(\.text)
        let said = lines.flatMap { SearchText.tokens($0.text).map(\.text) }

        // Dates: a month or a weekday was said, or it is the day of the meeting
        // and the statement uses it as that.
        var meetingDay = Set<Int>()
        for (index, word) in words.enumerated() {
            guard let date = dateWord(word), !said.contains(where: { dateWord($0) == date }) else { continue }
            guard isMeetingDate(words, index, cited) else { return .wrongNumber }
            meetingDay.formUnion(max(0, index - 2)...min(words.count - 1, index + 3))
        }
        let calendar = Calendar(identifier: .gregorian)
        let allowed = lines.flatMap { AskNumbers.amounts(in: $0.text, all: true) }
        let ownDates = meetingDay.isEmpty ? [] : cited.flatMap { line -> [Int] in
            let date = calendar.dateComponents([.day, .year], from: line.hit.date)
            return [date.day ?? 0, date.year ?? 0]
        }
        // "Speaker 1" is a name, not an amount.
        let counted = piece.replacingOccurrences(of: #"\bSpeaker \d+"#, with: "", options: .regularExpression)
        for amount in AskNumbers.amounts(in: counted) {
            let fits = allowed.contains { $0.value == amount.value && ($0.unit == nil || amount.unit == nil || $0.unit == amount.unit) }
            guard fits || (amount.unit == nil && ownDates.contains(amount.value)) else { return .wrongNumber }
        }

        // Most of its other words have to be in the lines, in some form.
        let telling = words.filter {
            $0.count >= 2 && !skip.contains($0) && !MeetingQuestion.idle.contains($0) && !MeetingQuestion.speech.contains($0)
                && !MeetingQuestion.decisionWords.contains($0) && !reporting.contains($0) && !AskNumbers.isNumberWord($0) && dateWord($0) == nil
        }
        count += telling.count
        func share(_ words: [String], in lines: [String]) -> Double {
            words.isEmpty ? 1 : Double(words.filter { word in lines.contains { alike(word, $0) } }.count) / Double(words.count)
        }
        let titles = cited.flatMap { SearchText.tokens($0.hit.title).map(\.text) }
        guard share(telling, in: said + titles) >= 0.4 else { return .notSaid }
        // Repeating the question proves nothing. What the statement adds to it
        // is the answer, and that has to come from the lines, not the title.
        let added = telling.filter { word in !question.topic.contains { alike(word, $0) } }
        guard share(added, in: said) >= 0.5 else { return .notSaid }
        if added.isEmpty, skip.isEmpty, AskNumbers.values(in: counted).isEmpty, share(telling, in: said) < 1 { return .notSaid }

        // "Does not want" and "wants" share every telling word.
        let clauses = lines.flatMap { Self.clauses($0.text) }
        for clause in Self.clauses(piece) {
            let own = clause.words.filter { telling.contains($0) }
            guard !own.isEmpty else { continue }
            let scored = clauses.map { said in (said, own.filter { word in said.words.contains { alike(word, $0) } }.count) }
            guard let best = scored.map(\.1).max(), best > 0, best * 2 >= own.count else { continue }
            if !scored.contains(where: { $0.1 == best && $0.0.isNegative == clause.isNegative }) { return .notSaid }
        }
        return nil
    }

    // MARK: People

    private static func key(_ line: AskEvidence.Line) -> String? { line.hit.speaker.map(SearchText.nameKey) }

    /// The text says that this person said or wants something, or is about them.
    private static func tells(_ name: String, _ text: String) -> Bool {
        let words = SearchText.tokens(text).filter { !$0.joined }.map(\.text)
        guard let at = words.firstIndex(of: name) else { return false }
        return at == 0 || words[(at + 1)...].prefix(3).contains { MeetingQuestion.speech.contains($0) }
    }

    /// Whoever a note is about comes first in it: "Dana: send the contract to Marek".
    private static func isOwner(_ person: MeetingQuestion.Person, of note: String) -> Bool {
        let own = SearchText.tokens(person.name).filter { !$0.joined }.map(\.text)
        return SearchText.tokens(note).filter { !$0.joined }.map(\.text).prefix(own.count).contains { own.contains($0) }
    }

    private static func mentions(
        _ tokens: [SearchText.Token], _ text: String, _ people: [MeetingQuestion.Person], ordinary: Set<String>, meKey: String
    ) -> [Mention] {
        let words = tokens.map(\.text)
        let utf8 = Array(text.utf8)
        let names = people.map { person in (person, SearchText.tokens(person.name).filter { !$0.joined }.map(\.text)) }
        var found: [Mention] = []
        var at = 0
        while at < words.count {
            var length = 0
            var who: [MeetingQuestion.Person] = []
            // The longest name wins: "Dana Jones" is not also Dana Smith.
            for (person, parts) in names where !parts.isEmpty {
                var matched = 0
                if words[at...].starts(with: parts) { matched = parts.count } else if parts.contains(words[at]) { matched = 1 }
                if matched > length { (length, who) = (matched, [person]) } else if matched == length, matched > 0 { who.append(person) }
            }
            if ["you", "i"].contains(words[at]), length == 0, let me = people.first(where: { $0.key == meKey }) { (length, who) = (1, [me]) }
            guard length > 0 else {
                at += 1
                continue
            }
            let isCapital = String(decoding: utf8[tokens[at].start..<tokens[at].end], as: UTF8.self).first?.isUppercase ?? false
            // "Will" is a name only when written like one.
            if length == 1, ordinary.contains(words[at]), !isCapital || (at == 0 && !(words.count > 1 && MeetingQuestion.speech.contains(words[1]))) {
                at += 1
                continue
            }
            let end = at + length
            let colon = tokens[end - 1].end < utf8.count && utf8[tokens[end - 1].end] == 0x3A
            // Up to the verb: "Dana really does think", but not past another name.
            let after = words[end...].prefix(4)
            let stop = after.firstIndex { word in names.contains { $0.1.contains(word) } } ?? after.endIndex
            let near = after[..<stop]
            let told = at >= 2 && words[at - 1] == "to" && words[at - 2] == "according"
            let isObject = at > 0 && ["to", "with", "for", "from", "by", "about", "of", "and"].contains(words[at - 1]) && !told && words[at - 1] != "and"
            let isCredited = colon || told || (!isObject && near.contains { MeetingQuestion.speech.contains($0) })
            let acts = !isObject && !isCredited && near.prefix(2).contains { ["will", "would", "plans", "is", "has", "took", "wants", "should", "must", "can"].contains($0) }
            found.append(Mention(range: at..<end, people: who, isCredited: isCredited, acts: acts))
            at = end
        }
        return found
    }

    private static func fits(_ person: MeetingQuestion.Person, _ mention: Mention, _ cited: [AskEvidence.Line], _ words: [String]) -> Bool {
        let own = cited.filter { key($0) == person.key }
        let notes = cited.filter { key($0) == nil && isOwner(person, of: $0.text) }
        let talkedAbout = cited.contains { AskEvidence.names($0.text, person) }
        guard mention.isCredited || mention.acts else { return !own.isEmpty || talkedAbout }
        // What somebody promises or will do comes from their own "I", from a
        // note that starts with them, or from a line that says it of them.
        let verbs = words[mention.range.upperBound...].prefix(4)
        let isPromise = mention.acts || verbs.contains { ["promise", "promised", "commit", "committed", "taken", "take", "took"].contains($0) }
        if isPromise {
            let first: Set<String> = ["i", "we", "me", "my", "us", "our"]
            if own.contains(where: { SearchText.tokens($0.text).contains { first.contains($0.text) } }) || !notes.isEmpty { return true }
            return !mention.isCredited && cited.contains { isOwner(person, of: $0.text) }
        }
        // "Dana agreed with Marek" needs Dana to agree.
        if verbs.contains(where: { ["agree", "agreed", "agrees"].contains($0) }) {
            return !notes.isEmpty || own.contains { SearchText.tokens($0.text).contains { agreeing.contains($0.text) } }
        }
        return !own.isEmpty || !notes.isEmpty
    }

    private static let agreeing: Set<String> = [
        "agree", "agreed", "yes", "yeah", "okay", "ok", "fine", "good", "sure", "true", "right", "same", "exactly", "convinces", "works", "live",
    ]
    /// What can be said to say something without being a name.
    private static let subjects: Set<String> = [
        "they", "we", "he", "she", "it", "team", "everyone", "everybody", "nobody", "somebody", "someone", "no", "customers", "people",
        "notes", "meeting", "speaker", "users", "clients", "one", "both", "all", "others", "that", "this", "who", "also", "later", "then",
        "initially", "originally",
    ]

    // MARK: Yes and no

    private static let negations: Set<String> = [
        "not", "no", "never", "nobody", "none", "nothing", "without", "cannot", "neither", "nor", "dont", "doesnt", "didnt", "isnt",
        "wasnt", "arent", "werent", "wont", "cant", "couldnt", "wouldnt", "shouldnt", "hasnt", "havent", "hadnt",
    ]
    private static let joints: Set<String> = ["but", "because", "while", "although", "so", "and", "if", "since", "though", "when"]

    private static func clauses(_ text: String) -> [(words: [String], isNegative: Bool)] {
        var result: [(words: [String], isNegative: Bool)] = []
        for sentence in text.split(whereSeparator: { ".,;:?!".contains($0) }) {
            var current: (words: [String], isNegative: Bool) = ([], false)
            for token in SearchText.tokens(String(sentence)) {
                if negations.contains(token.text) { current.isNegative.toggle() }
                if joints.contains(token.text) {
                    if !current.words.isEmpty { result.append(current) }
                    current = ([], false)
                } else {
                    current.words.append(token.text)
                }
            }
            if !current.words.isEmpty { result.append(current) }
        }
        return result
    }

    // MARK: Dates

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// 1 to 12 for months, 101 to 107 for weekdays. "May" and "march" are often
    /// other words, but then the lines have them too.
    private static func dateWord(_ word: String) -> Int? {
        if let month = months.firstIndex(of: word) { return month + 1 }
        if let day = weekdays.firstIndex(of: word) { return day + 101 }
        guard word.count == 3, word != "sat", word != "sun", word != "wed" else { return nil }
        return months.firstIndex { $0.hasPrefix(word) }.map { $0 + 1 }
    }

    private static let changes: Set<String> = [
        "raised", "moved", "capped", "decided", "agreed", "set", "changed", "lowered", "chosen", "chose", "approved", "settled", "said",
        "mentioned", "noted", "discussed", "reported", "meeting", "made", "increased", "reduced", "asked", "told", "confirmed", "suggested",
        "proposed", "dropped", "postponed", "delayed", "offered", "took", "stated", "booked",
    ]

    /// "Raised to 52 thousand on Friday, December 4", not "moved to December 4".
    private static func isMeetingDate(_ words: [String], _ index: Int, _ cited: [AskEvidence.Line]) -> Bool {
        let calendar = Calendar(identifier: .gregorian)
        guard let word = dateWord(words[index]), cited.contains(where: { line in
            let date = calendar.dateComponents([.month, .weekday], from: line.hit.date)
            return date.month == word || (date.weekday ?? 0) + 100 == word
        }) else { return false }
        // Back over "Friday" in "on Friday, December 4".
        var start = index
        while start > 0, dateWord(words[start - 1]) != nil { start -= 1 }
        guard start > 0, ["on", "in", "of", "during", "from"].contains(words[start - 1]) else { return false }
        if start == 1 { return true }
        if start >= 2, words[start - 2] == "meeting" { return true }
        guard let verb = words[..<(start - 1)].lastIndex(where: changes.contains) else { return false }
        return !words[(verb + 1)..<(start - 1)].contains { ["is", "are", "will", "be", "being", "that", "launch", "due", "start", "starts"].contains($0) }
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
        let values = AskNumbers.values(in: text)
        guard words.count >= 2 else { return first }
        let ranked = evidence.lines.map { line -> (line: AskEvidence.Line, score: Int) in
            let said = SearchText.tokens(line.text + " " + (line.hit.speaker ?? "")).map(\.text)
            let shared = words.filter { word in said.contains { alike(word, $0) } }.count
            return (line, shared + 2 * values.intersection(AskNumbers.values(in: line.text, all: true)).count)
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
            AskNumbers.values(in: statement.text).isSubset(of: AskNumbers.values(in: earlier.text))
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
        "discussed", "discussion", "yes", "confirmed", "believes", "date", "notes", "plan", "planned", "plans",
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
                let date = Calendar(identifier: .gregorian).dateComponents([.day, .month, .year], from: line.hit.date)
                return date.month == month + 1 && date.year == year && (day == nil || date.day == day)
            }
            if isMeeting || cited.contains(where: { AskNumbers.values(in: $0.text, all: true).contains(year) }) { continue }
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
}
