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
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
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
        // A question is no answer.
        guard !text.hasSuffix("?") else { return refuse(.notSaid) }
        // "Speaker 2, maybe Dana" is what the prompt calls a guess. The guess is
        // shown next to the statement, not as a part of it.
        let text = withoutBorrowedYear(
            text.replacingOccurrences(of: #"(\b(?:Speaker \d+|Someone)),? \(?maybe \p{Lu}\w*(?: \p{Lu}\w*)*\)?,?"#, with: "$1", options: .regularExpression), cited)
        let tokens = SearchText.tokens(text).filter { !$0.joined }
        let words = tokens.map(\.text)

        // A question about what someone said is answered by their own lines.
        if !question.speakers.isEmpty {
            let fits = cited.contains { line in
                question.speakers.contains { isBy($0, line) || (key(line) == nil && isOwner($0, of: line.text)) }
            }
            guard fits else { return refuse(.wrongPerson) }
        }

        // "When does Renata start?" is not answered by a meeting that never mentions her.
        if !question.about.isEmpty {
            let meetings = Set(cited.map(\.hit.item))
            let there = evidence.lines.filter { meetings.contains($0.hit.item) }.contains { line in
                let text = [line.text, line.hit.title, line.hit.speaker ?? "", line.hit.guess ?? ""].joined(separator: " ")
                return SearchText.tokens(text).contains { word in question.about.contains { alike($0, word.text) } }
                    || question.others.contains { isBy($0, line) }
            }
            guard there else { return refuse(.notSaid) }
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
        for line in cited {
            if let guess = line.hit.guess, !everyone.contains(where: { $0.key == SearchText.nameKey(guess) }) {
                everyone.append(.init(key: SearchText.nameKey(guess), name: guess))
            }
        }
        let mentions = mentions(tokens, text, everyone, ordinary: question.ordinaryNames, meKey: meKey)
        // "Speaker 13" when no such voice said any of the lines.
        for index in words.indices.dropLast() where words[index] == "speaker" && Int(words[index + 1]) != nil {
            guard cited.contains(where: { key($0) == "speaker" + words[index + 1] }) else { return refuse(.wrongPerson) }
        }
        var named = Set<Int>()
        for mention in mentions {
            named.formUnion(mention.range)
            guard mention.people.contains(where: { fits($0, mention, cited, words, everyone, isTold: mentions.contains { $0.isCredited && $0.range.lowerBound < mention.range.lowerBound }) }) else { return refuse(.wrongPerson) }
        }
        // "You approved it" is about the user, unless somebody said "you" in the line.
        if let you = words.firstIndex(of: "you"), !named.contains(you), !(you + 1 < words.count && ["need", "can", "have"].contains(words[you + 1])), !cited.contains(where: { SearchText.tokens($0.text).contains { $0.text == "you" } }) {
            guard cited.contains(where: { key($0) == meKey }) else { return refuse(.wrongPerson) }
        }
        // "Omar said ..." about somebody no line knows.
        for index in words.indices.dropLast() where !named.contains(index) && (credits.contains(words[index + 1]) || modals.contains(words[index + 1])) {
            let isName = String(decoding: Array(text.utf8)[tokens[index].start..<tokens[index].end], as: UTF8.self).first?.isUppercase ?? false
            guard isName, words[index] != "you", !subjects.contains(words[index]), dateWord(words[index]) == nil else { continue }
            let isPromise = modals.contains(words[index + 1]) || promising.contains(words[index + 1])
            let isThere = cited.contains { line in
                isPromise ? tells(words[index], line.text) : SearchText.tokens(line.text).contains { $0.text == words[index] }
            }
            // A thing can come first too: "Pricing will change".
            let isTopic = question.topic.contains { alike($0, words[index]) }
            guard isThere || isTopic else { return refuse(.wrongPerson) }
        }

        // Each part is held against the lines of whoever it credits.
        let credited = mentions.filter(\.isCredited)
        var parts: [(words: Range<Int>, lines: [AskEvidence.Line])] = []
        if credited.isEmpty {
            parts = [(0..<words.count, cited)]
        } else {
            for (index, credit) in credited.enumerated() {
                let start = index == 0 ? 0 : credit.range.lowerBound
                let end = index + 1 < credited.count ? credited[index + 1].range.lowerBound : words.count
                let own = cited.filter { line in
                    credit.people.contains { isBy($0, line) || (key(line) == nil && isOwner($0, of: line.text)) }
                }
                // What people agree on is often said by the other one.
                let agrees = words[credit.range.upperBound..<end].prefix(4).contains { agreement.contains($0) }
                parts.append((start..<end, own.isEmpty || agrees ? cited : own))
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
        if telling == 0 {
            // "April 14" and "Dana" answer a question when the line is about it.
            // "Yes" says nothing that could be checked.
            let isSomething = !mentions.isEmpty || !AskNumbers.values(in: text).isEmpty || words.contains { dateWord($0) != nil }
            let said = cited.flatMap { SearchText.tokens($0.text + " " + $0.hit.title).map(\.text) }
            guard isSomething, question.topic.contains(where: { word in said.contains { alike(word, $0) } })
                    || question.speakers.contains(where: { person in cited.contains { isBy(person, $0) } })
            else { return refuse(.notSaid) }
        }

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
        let piece = withoutMeetingDate(piece, cited)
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
            let fits = allowed.contains {
                $0.value == amount.value && ($0.unit == nil || amount.unit == nil || $0.unit == amount.unit)
                    && ($0.per == nil || amount.per == nil || $0.per == amount.per)
            }
            guard fits || (amount.unit == nil && ownDates.contains(amount.value)) else { return .wrongNumber }
        }

        // Most of its other words have to be in the lines, in some form.
        let telling = words.filter {
            $0.count >= 2 && !skip.contains($0) && !MeetingQuestion.idle.contains($0) && !MeetingQuestion.speech.contains($0)
                && !MeetingQuestion.decisionWords.contains($0) && !reporting.contains($0) && !AskNumbers.isNumberWord($0) && dateWord($0) == nil
        }
        count += telling.count
        func share(_ words: [String], in lines: [String]) -> Double {
            words.isEmpty ? 1 : Double(words.filter { word in lines.contains { alike(word, $0) || isSameWay(word, $0) } }.count) / Double(words.count)
        }
        let titles = cited.flatMap { SearchText.tokens($0.hit.title).map(\.text) }
        guard share(telling, in: said + titles) >= 0.4 else { return .notSaid }
        // Repeating the question proves nothing. What the statement adds to it
        // is the answer, and that has to come from the lines, not the title.
        let added = telling.filter { word in !question.topic.contains { alike(word, $0) } }
        guard share(added, in: said) >= 0.5 else { return .notSaid }
        if added.isEmpty, skip.isEmpty, AskNumbers.values(in: counted).isEmpty, share(telling, in: said) < 1 { return .notSaid }

        // Small words that turn a sentence around.
        for (one, other) in opposites {
            let own = (words.contains(where: one.contains), words.contains(where: other.contains))
            let their = (said.contains(where: one.contains), said.contains(where: other.contains))
            if own == (true, false), their == (false, true) { return .notSaid }
            if own == (false, true), their == (true, false) { return .notSaid }
        }
        let spaced = " " + words.joined(separator: " ") + " "
        let isUnsettled = words.contains(where: unsettled.contains)
            || [" still open ", " is open ", " remains open ", " left open ", " open question ", " are open ", " an open "].contains(where: spaced.contains)
        let isDoubtful = isUnsettled || words.contains(where: doubtful.contains)
        // "Does not want the flat fee" and "wants the flat fee" share every
        // telling word. What counts is which of them the "not" is about.
        // Months, weekdays and numbers count here too: "April, not March".
        let own = negated(piece, asked: true)
        let their = lines.map { negated($0.text, asked: false) }
        for word in words where !isUnsettled && !own.contrast.contains(word) && (telling.contains(word) || dateWord(word) != nil || AskNumbers.isNumberWord(word)) {
            func isSame(_ other: String) -> Bool { dateWord(word) != nil || AskNumbers.isNumberWord(word) ? word == other : alike(word, other) }
            // "I do not think it is ready" is about all of it.
            if !own.isNegative, their.contains(where: { $0.all.contains(where: isSame) }), !their.contains(where: { said in
                said.words.contains(where: isSame) && !said.all.contains(where: isSame) && !said.about.contains(where: isSame)
            }) { return .notSaid }
            let places = their.flatMap { said in said.words.filter { isSame($0) && !said.all.contains($0) }.map { said.about.contains($0) } }
            guard !places.isEmpty else { continue }
            if own.about.contains(word) ? !places.contains(true) && !their.contains(where: { $0.all.contains(where: isSame) }) : !places.contains(false) { return .notSaid }
        }
        // "From March to April" the other way around.
        if isTurnedAround(words, lines) { return .notSaid }
        // "Next month" for "next week".
        let (when, saidWhen) = (relative(words), lines.reduce(into: Set<String>()) { $0.formUnion(relative(SearchText.tokens($1.text).filter { !$0.joined }.map(\.text))) })
        if !when.isEmpty, !saidWhen.isEmpty, when.isDisjoint(with: saidWhen) { return .wrongNumber }
        let clauses = lines.flatMap { Self.clauses($0.text) }
        for clause in Self.clauses(piece) {
            let own = clause.words.filter { telling.contains($0) }
            guard !own.isEmpty else { continue }
            let scored = clauses.map { said in (said, own.filter { word in said.words.contains { alike(word, $0) } }.count) }
            guard let best = scored.map(\.1).max(), best > 0, best * 2 >= own.count else { continue }
            let same = scored.filter { $0.1 == best }.map(\.0)
            // "Should we cancel it?" does not say that it was cancelled.
            if !isDoubtful, !clause.isCondition, same.allSatisfy(\.isAsked) { return .notSaid }
            // "Pro is fourteen" next to "starter is twelve" does not make pro twelve.
            let amounts = Set(clause.amounts)
            let things = own.filter { !AskNumbers.isUnit($0) }
            let isConflict = !amounts.isEmpty && same.allSatisfy { !$0.amounts.isEmpty && amounts.isDisjoint(with: $0.amounts) }
            if isConflict, !clauses.contains(where: { said in
                !amounts.isDisjoint(with: said.amounts) && things.contains { word in said.words.contains { alike(word, $0) } }
            }) { return .wrongNumber }
        }
        return nil
    }

    private static let opposites: [(Set<String>, Set<String>)] = [
        (["up", "increase", "increased", "increases", "raise", "raised", "raises", "higher", "grew", "grow", "rose", "rise"],
            ["down", "decrease", "decreased", "decreases", "lowered", "lower", "reduced", "reduce", "fell", "dropped", "cut"]),
        (["more"], ["less", "fewer"]), (["before"], ["after"]), (["above"], ["below", "under"]),
    ]
    /// "Increased" for "goes up".
    private static func isSameWay(_ a: String, _ b: String) -> Bool {
        opposites.contains { ($0.0.contains(a) && $0.0.contains(b)) || ($0.1.contains(a) && $0.1.contains(b)) }
    }

    /// The statement itself says that something is not settled.
    private static let unsettled: Set<String> = ["undecided", "unclear", "unresolved", "unsettled", "whether", "unknown", "wondered"]
    private static let doubtful: Set<String> = [
        "if", "asked", "asks", "might", "could", "considered", "unless", "when", "maybe", "perhaps", "would", "rather", "suggested", "suggests",
        "proposed", "proposes", "prefers", "preferred", "wondering",
    ]

    // MARK: People

    /// Said by this person, or by a voice that may be theirs.
    private static func isBy(_ person: MeetingQuestion.Person, _ line: AskEvidence.Line) -> Bool {
        key(line) == person.key || line.hit.guess.map(SearchText.nameKey) == person.key
    }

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
                // "Speaker 2" only as a whole: "2 weeks" is not about that voice.
                let isVoice = parts.count == 2 && parts[0] == "speaker"
                if words[at...].starts(with: parts) { matched = parts.count } else if !isVoice, parts.contains(words[at]) { matched = 1 }
                if matched > length { (length, who) = (matched, [person]) } else if matched == length, matched > 0 { who.append(person) }
            }
            // In a quoted line "I" is whoever is quoted, and "you" is often anyone.
            if ["you", "i"].contains(words[at]), length == 0, at > 0 && words[at - 1] == "by" || at + 1 < words.count && !["need", "can", "have"].contains(words[at + 1]) && (words[at] == "you" || credits.contains(words[at + 1]) || at == 0),
                !found.contains(where: \.isCredited), let me = people.first(where: { $0.key == meKey }) { (length, who) = (1, [me]) }
            guard length > 0 else {
                at += 1
                continue
            }
            let isCapital = String(decoding: utf8[tokens[at].start..<tokens[at].end], as: UTF8.self).first?.isUppercase ?? false
            // "Will" is a name only when written like one.
            if length == 1, ordinary.contains(words[at]), !isCapital || (at == 0 && !(words.count > 1 && (credits.contains(words[1]) || modals.contains(words[1]) && words.count > 2 && words[2] != "be"))) {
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
            let isCredited = colon || told || (!isObject && near.indices.contains { credits.contains(near[$0]) && words[$0 - 1] != "to" })
            let acts = !isObject && !isCredited && !near.isEmpty
            found.append(Mention(range: at..<end, people: who, isCredited: isCredited, acts: acts))
            at = end
        }
        return found
    }

    private static func fits(
        _ person: MeetingQuestion.Person, _ mention: Mention, _ cited: [AskEvidence.Line], _ words: [String],
        _ everyone: [MeetingQuestion.Person], isTold: Bool
    ) -> Bool {
        let own = cited.filter { isBy(person, $0) }
        let notes = cited.filter { key($0) == nil && isOwner(person, of: $0.text) }
        let talkedAbout = cited.contains { AskEvidence.names($0.text, person) }
        let theirNames = Set(everyone.filter { $0.key != person.key }.flatMap { SearchText.tokens($0.name).map(\.text) })
        let verbs = words[mention.range.upperBound...].filter { !theirNames.contains($0) && $0 != "and" }.prefix(4)
        if mention.isCredited, !verbs.contains(where: promising.contains) {
            // "Dana agreed with Marek" needs Dana to agree.
            if verbs.contains(where: agreement.contains) {
                return !notes.isEmpty || own.contains { SearchText.tokens($0.text).contains { agreeing.contains($0.text) } }
            }
            // "Marek said that Dana wants it" rests on Marek's line.
            return !own.isEmpty || !notes.isEmpty || (isTold && talkedAbout)
        }
        guard mention.acts || mention.isCredited else { return !own.isEmpty || talkedAbout }

        // Who does something: "I" or "we" before that word in their own line,
        // their name before it in any line, or a note that starts with them.
        if !notes.isEmpty { return true }
        let first: Set<String> = ["i", "we", "me", "my", "us", "our"]
        let others = Set(everyone.filter { $0.key != person.key }.flatMap { SearchText.tokens($0.name).map(\.text) })
        let mine = Set(SearchText.tokens(person.name).map(\.text))
        let verb = verbs.first { !MeetingQuestion.idle.contains($0) && !modals.contains($0) && !credits.contains($0) && !reporting.contains($0) }
        func doer(_ line: AskEvidence.Line, isOwn: Bool) -> Bool? {
            let said = SearchText.tokens(line.text).filter { !$0.joined }.map(\.text)
            guard let verb, let at = said.firstIndex(where: { alike(verb, $0) }) else { return nil }
            for word in said[..<at].reversed().prefix(6) {
                if mine.contains(word) { return true }
                if first.contains(word) { return isOwn }
                if others.contains(word) || ["you", "he", "she", "they"].contains(word) { return false }
                // Any other thing right before the word is what does it.
                if !MeetingQuestion.idle.contains(word), !modals.contains(word), !word.hasSuffix("ly"), !credits.contains(word) { return false }
            }
            return nil
        }
        let judged = own.map { doer($0, isOwn: true) } + cited.filter { !isBy(person, $0) }.map { doer($0, isOwn: false) }
        if judged.contains(true) { return true }
        if judged.contains(false) { return false }
        // The word is not in the lines: then at least they speak of themselves, or are spoken of.
        return own.contains { SearchText.tokens($0.text).contains { first.contains($0.text) } }
            || (!mention.isCredited && (talkedAbout || !own.isEmpty))
    }

    private static let promising: Set<String> = ["promise", "promised", "promises", "commit", "committed", "commits", "taken", "take", "took", "takes"]
    private static let agreement: Set<String> = ["agree", "agreed", "agrees"]
    private static let modals: Set<String> = ["will", "would", "should", "must", "can", "plans", "shall"]
    /// Every way a small model credits somebody.
    private static let credits: Set<String> = MeetingQuestion.speech.union([
        "prefers", "suggests", "proposes", "agrees", "believes", "believe", "believed", "mentions", "recommends", "promises", "offers",
        "asks", "likes", "argues", "explains", "reports", "claims", "worries", "commits", "needs", "answers", "responds", "favors", "favours",
        "favored", "favoured", "supports", "supported", "states", "stated", "noted", "notes", "added", "adds", "considers", "considered", "hopes", "hoped",
        "expects", "expected", "confirmed", "confirms", "insisted", "insists", "disagreed", "disagrees", "objected", "warned", "warns",
        "pointed", "emphasized", "highlighted", "expressed", "stressed",
    ])

    private static let agreeing: Set<String> = [
        "agree", "agreed", "yes", "yeah", "okay", "ok", "fine", "good", "sure", "true", "right", "same", "exactly", "convinces", "works", "live",
    ]
    /// What can be said to say something without being a name.
    private static let subjects: Set<String> = [
        "i",        "they", "we", "he", "she", "it", "team", "everyone", "everybody", "nobody", "somebody", "someone", "no", "customers", "people",
        "notes", "meeting", "speaker", "users", "clients", "one", "both", "all", "others", "that", "this", "who", "also", "later", "then",
        "initially", "originally",
    ]

    // MARK: Yes and no

    private static let negations: Set<String> = [
        "not", "no", "never", "nobody", "none", "nothing", "without", "cannot", "neither", "nor", "dont", "doesnt", "didnt", "isnt",
        "refused", "refuses", "against", "doubt", "doubts", "almost", "nearly", "wasnt", "arent", "werent", "wont", "cant", "couldnt", "wouldnt", "shouldnt", "hasnt", "havent", "hadnt",
    ]
    private static let joints: Set<String> = ["but", "because", "while", "although", "so", "and", "if", "since", "though", "when"]

    /// The words of a text, the ones a "not", "no" or "nobody" is about, which
    /// is the first telling word after it, and the ones in "I do not think ...",
    /// which is about all that follows. Questions are left out unless `asked`.
    private static func negated(_ text: String, asked: Bool)
        -> (words: [String], about: Set<String>, all: Set<String>, contrast: Set<String>, isNegative: Bool)
    {
        var words: [String] = []
        var about = Set<String>()
        var all = Set<String>()
        var contrast = Set<String>()
        var isNegative = false
        func isTelling(_ word: String) -> Bool {
            !MeetingQuestion.idle.contains(word) && !MeetingQuestion.speech.contains(word) && word.count >= 2 && word != "longer" && word != "any"
        }
        for part in parts(text) where asked || !part.isAsked {
            let tokens = part.tokens
            words += tokens.map(\.text)
            for (index, token) in tokens.enumerated() {
                let after = tokens[(index + 1)...].filter { !$0.joined }.map(\.text)
                // "The harbor instead of the mill", "the harbor rather than the mill"
                let isInstead = (token.text == "instead" && after.first == "of") || (token.text == "rather" && after.first == "than")
                guard negations.contains(token.text) || isInstead else { continue }
                // "No, I think ..." answers something else.
                if index == 0, token.text == "no", let next = after.first,
                    ["i", "we", "it", "that", "the", "you", "they", "he", "she"].contains(next) { continue }
                let isCannot = ["cannot", "cant"].contains(token.text)
                if let think = after.prefix(3).firstIndex(where: { ["think", "believe"].contains($0) }), !isInstead {
                    // "I can't believe it came" means that it came.
                    if !isCannot { all.formUnion(after[(think + 1)...].prefix(8).filter(isTelling)) }
                    continue
                }
                // "We did not expect it to break": it broke.
                if after.prefix(3).contains("expect") { continue }
                if !isInstead { isNegative = true }
                for word in after.prefix(6) where isTelling(word) {
                    // In a statement this is only a contrast: "per seat, rather than
                    // a flat fee" is fine whatever was said about the flat fee.
                    if isInstead, asked { contrast.insert(word) } else { about.insert(word) }
                    break
                }
            }
        }
        return (words, about, all, contrast, isNegative)
    }

    private struct Part {
        var text: String
        var tokens: [SearchText.Token]
        /// A question, a condition or a maybe, not a fact.
        var isAsked: Bool
        /// Starts with "if" or "when", and may rest on a line that does.
        var isCondition: Bool
    }

    /// A text cut at punctuation and at words such as "because". Speech comes in
    /// long lines with little punctuation, so a doubt counts for its own part.
    private static func parts(_ text: String) -> [Part] {
        var result: [Part] = []
        let utf8 = Array(text.utf8)
        let tokens = SearchText.tokens(text)
        let plain = tokens.filter { !$0.joined }
        guard !plain.isEmpty else { return [] }
        func gap(after index: Int) -> String {
            let end = index + 1 < plain.count ? plain[index + 1].start : utf8.count
            return String(decoding: utf8[plain[index].end..<max(plain[index].end, end)], as: UTF8.self)
        }
        var sentence = 0
        while sentence < plain.count {
            var end = sentence
            while end + 1 < plain.count, !gap(after: end).contains(where: { ".?!;".contains($0) }) || isNumber(plain[end].text) && isNumber(plain[end + 1].text) && gap(after: end) == "." { end += 1 }
            let isQuestion = gap(after: end).contains("?")
            let first = result.count
            var at = sentence
            var opener = ""
            while at <= end {
                var stop = at
                func isJoint(_ index: Int) -> Bool {
                    guard joints.contains(plain[index].text) || ["unless", "whether"].contains(plain[index].text) else { return false }
                    // "Two hundred and twelve" is not two parts.
                    return !(plain[index].text == "and" && index > sentence && index < end && AskNumbers.isNumberWord(plain[index - 1].text) && AskNumbers.isNumberWord(plain[index + 1].text))
                }
                if isJoint(at) {
                    opener = plain[at].text
                    at += 1
                    guard at <= end else { break }
                    stop = at
                }
                if isJoint(stop) { continue }
                var isComma = false
                while stop < end, !isJoint(stop + 1) {
                    let gap = gap(after: stop)
                    if gap.contains(where: { ",:".contains($0) }), !(isNumber(plain[stop].text) && isNumber(plain[stop + 1].text) && gap.count == 1) {
                        isComma = true
                        break
                    }
                    stop += 1
                }
                let own = Array(plain[at...stop])
                let words = own.map(\.text)
                let next = stop + 1 <= end ? plain[stop + 1].text : ""
                let follows = stop + 2 <= end ? plain[(stop + 2)...min(end, stop + 4)].map(\.text) : []
                // "We cancel it if sales drop" is a condition, "it is in April, if I remember" is not.
                let isConditional = !isComma && (next == "unless" || next == "if" && !isPhrase(follows, before: words.last ?? ""))
                let isDoubt = words.contains { ["might", "maybe", "perhaps", "could", "would"].contains($0) } || words.starts(with: ["in", "case"])
                let starts = result.count == first && opener.isEmpty && words.count > 2 && asking.contains(words[0])
                let isOpened = ["if", "unless", "whether"].contains(opener) || (opener == "when" && at == sentence + 1 && !isComma)
                let joined = tokens.filter { $0.joined && $0.start >= own[0].start && $0.end <= own[own.count - 1].end + 2 }
                let start = own[0].start
                result.append(
                    Part(
                        text: String(decoding: utf8[start..<min(utf8.count, own[own.count - 1].end + 1)], as: UTF8.self),
                        tokens: (own + joined).sorted { ($0.start, $0.joined ? 1 : 0) < ($1.start, $1.joined ? 1 : 0) },
                        isAsked: isQuestion || isConditional || isDoubt || starts || isOpened, isCondition: ["if", "when"].contains(opener)))
                opener = ""
                at = stop + 1
            }
            sentence = end + 1
        }
        return result
    }

    private static func isNumber(_ word: String) -> Bool { word.first?.isNumber == true }

    /// "If you have questions", "if I remember correctly", "even if": nothing hangs on these.
    private static func isPhrase(_ after: [String], before: String) -> Bool {
        if ["even", "know", "as"].contains(before) { return true }
        return [["you", "have"], ["i", "remember"], ["you", "want"], ["you", "need"], ["i", "am"], ["you", "ask"], ["that", "is"], ["i", "recall"], ["you", "like"]].contains { after.starts(with: $0) }
    }

    /// "Next week", "last month": a time that moves with the day it was said.
    private static func relative(_ words: [String]) -> Set<String> {
        Set(zip(words, words.dropFirst()).filter { ["next", "last", "this"].contains($0.0) && (AskNumbers.isUnit($0.1) || dateWord($0.1) != nil) }.map { "\($0.0) \($0.1)" })
    }

    /// Whether "from X to Y" goes against the lines: they say "from Y to X", or
    /// the meeting with Y came before the one with X.
    private static func isTurnedAround(_ words: [String], _ lines: [AskEvidence.Line]) -> Bool {
        func ends(_ words: [String]) -> (from: Set<String>, to: Set<String>)? {
            guard let from = words.firstIndex(of: "from"), let to = words[from...].firstIndex(of: "to"), to - from <= 6 else { return nil }
            func keys(_ part: ArraySlice<String>) -> Set<String> {
                let text = part.joined(separator: " ")
                let dates = part.compactMap(dateWord).map { "@\($0)" }
                let amounts = AskNumbers.values(in: text).map { "#\($0)" }
                let rest = part.filter { dateWord($0) == nil && !AskNumbers.isNumberWord($0) && !AskNumbers.isUnit($0) && !MeetingQuestion.idle.contains($0) && !reporting.contains($0) }
                return Set(dates + amounts + (dates.isEmpty && amounts.isEmpty ? rest : []))
            }
            let (one, two) = (keys(words[(from + 1)..<to]), keys(words[(to + 1)...].prefix(4)))
            return one.isEmpty || two.isEmpty ? nil : (one, two)
        }
        // "Down from twelve to fourteen", and "before" for what is newest.
        let newest = lines.map(\.hit.date).max()
        let values = AskNumbers.values(in: words.joined(separator: " "))
        if words.contains(where: { ["before", "previously", "initially", "originally"].contains($0) }), values.count == 1, let newest, lines.contains(where: { $0.hit.date < newest }),
            !lines.contains(where: { $0.hit.date < newest && !AskNumbers.values(in: $0.text, all: true).isDisjoint(with: values) }) { return true }
        func number(_ keys: Set<String>) -> Int? { keys.compactMap { $0.hasPrefix("#") ? Int($0.dropFirst()) : nil }.first }
        if let own = ends(words), let from = number(own.from), let to = number(own.to), from != to {
            let (up, down) = (words.contains(where: opposites[0].0.contains), words.contains(where: opposites[0].1.contains))
            if up != down, up != (to > from) { return true }
        }
        // "April instead of March" is from March to April.
        var turned = words
        if let at = words.firstIndex(of: "instead"), at + 1 < words.count, words[at + 1] == "of", at > 0 {
            turned = ["from"] + words[(at + 2)...].prefix(3) + ["to"] + words[max(0, at - 3)..<at]
        }
        guard let own = ends(words) ?? ends(turned) else { return false }
        var (before, after): ([Date], [Date]) = ([], [])
        for line in lines {
            let said = SearchText.tokens(line.text).filter { !$0.joined }.map(\.text)
            if let theirs = ends(said) {
                if !theirs.from.isDisjoint(with: own.from), !theirs.to.isDisjoint(with: own.to) { return false }
                if !theirs.from.isDisjoint(with: own.to), !theirs.to.isDisjoint(with: own.from) { return true }
            }
            let keys = Set(said.compactMap(dateWord).map { "@\($0)" } + AskNumbers.values(in: line.text).map { "#\($0)" } + said)
            let (hasFrom, hasTo) = (!keys.isDisjoint(with: own.from), !keys.isDisjoint(with: own.to))
            if hasFrom, !hasTo { before.append(line.hit.date) }
            if hasTo, !hasFrom { after.append(line.hit.date) }
        }
        guard let first = before.min(), let last = after.max() else { return false }
        return first > last
    }

    private struct Clause {
        var words: [String]
        var isAsked: Bool
        var isCondition: Bool
        var amounts: [Int]
    }

    private static let asking: Set<String> = ["is", "are", "was", "were", "do", "does", "did", "should", "could", "can", "shall", "would", "will"]

    private static func clauses(_ text: String) -> [Clause] {
        parts(text).map { part in
            Clause(
                words: part.tokens.map(\.text), isAsked: part.isAsked, isCondition: part.isCondition,
                amounts: AskNumbers.values(in: part.text, all: true).filter { $0 != 1 }.sorted())
        }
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

    /// "(December 9)" and "December 9: ..." only say when the meeting was.
    private static func withoutMeetingDate(_ text: String, _ cited: [AskEvidence.Line]) -> String {
        let month = "(?:\(months.joined(separator: "|"))|\(months.map { String($0.prefix(3)) }.joined(separator: "|")))"
        let weekday = "(?:(?:\(weekdays.joined(separator: "|"))),? )?"
        let pattern = "\\(\\s*\(weekday)(\(month)\\.? \\d{1,2})(?:, \\d{4})?\\s*\\)|^\\s*(?:on )?\(weekday)(\(month)\\.? \\d{1,2})(?:, \\d{4})?:"
        guard let found = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return text }
        let words = SearchText.tokens(String(text[found])).map(\.text).filter { $0 != "on" && !weekdays.contains($0) }
        guard let named = words.first.flatMap(dateWord), let day = words.dropFirst().first.flatMap({ Int($0) }) else { return text }
        let isMeeting = cited.contains { line in
            let date = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: line.hit.date)
            return date.month == named && date.day == day
        }
        return isMeeting ? text.replacingCharacters(in: found, with: " ") : text
    }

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
        let after = words[(index + 1)...].prefix(4)
        // "In the December 9 meeting", "as of December 9"
        if after.contains("meeting") { return true }
        guard start > 0, ["on", "in", "of", "during"].contains(words[start - 1]) else { return false }
        if start >= 2, ["meeting", "as"].contains(words[start - 2]) { return true }
        // "On December 9 Dana said", not "on December 9 the app launches".
        // The same after "Later," or "Then,".
        if words[..<(start - 1)].allSatisfy({ MeetingQuestion.idle.contains($0) || reporting.contains($0) }) {
            return words[(index + 1)...].contains { changes.contains($0) || credits.contains($0) || ["was", "were"].contains($0) }
        }
        // "The price was twelve dollars on November 12", but not "the launch was on November 12".
        if let was = words[..<(start - 1)].lastIndex(where: { ["was", "were"].contains($0) }), start - 1 - was > 1,
            words[(was + 1)..<(start - 1)].contains(where: AskNumbers.isNumberWord) { return true }
        guard let verb = words[..<(start - 1)].lastIndex(where: changes.contains) else { return false }
        return !words[(verb + 1)..<(start - 1)].contains { ["is", "are", "will", "be", "being", "that", "launch", "due", "start", "starts"].contains($0) }
    }

    /// The same, and when the model gave no line or the wrong one, looks for the
    /// line itself. What it finds has to pass every check a cited line does.
    static func checkOrLink(
        _ text: String, _ numbers: [Int], _ evidence: AskEvidence, _ question: MeetingQuestion,
        people: [MeetingQuestion.Person], me: String = "", id: Int = 0
    ) -> Result<AskStatement, Rejected> {
        var numbers = numbers
        if numbers.count > 5 { numbers = Array(best(text, evidence.lines.filter { numbers.contains($0.number) }).prefix(5)).sorted() }
        let first = check(text, numbers, evidence, question, people: people, me: me, id: id)
        guard case .failure = first else { return first }
        let ranked = best(text, evidence.lines).prefix(4)
        for tries in [ranked.prefix(1), ranked.prefix(2), ranked.prefix(3)] where !tries.isEmpty {
            let linked = check(text, tries.sorted(), evidence, question, people: people, me: me, id: id)
            if case .success = linked { return linked }
        }
        return first
    }

    /// Whether a line has some of what the statement says.
    static func shares(_ line: SearchHit, with statement: String) -> Bool {
        let said = SearchText.tokens(line.text).map(\.text)
        return SearchText.tokens(statement).contains { word in
            word.text.count >= 3 && !MeetingQuestion.idle.contains(word.text) && !credits.contains(word.text) && said.contains { alike(word.text, $0) }
        }
    }

    /// The one of these lines that says most of the statement.
    static func closest(to statement: String, among lines: [SearchHit]) -> SearchHit {
        let words = Set(SearchText.tokens(statement).map(\.text).filter { $0.count >= 3 && !MeetingQuestion.idle.contains($0) })
        func shared(_ line: SearchHit) -> Int {
            let said = SearchText.tokens(line.text).map(\.text)
            return words.filter { word in said.contains { alike(word, $0) } }.count
        }
        return lines.dropFirst().reduce(lines[0]) { shared($1) > shared($0) ? $1 : $0 }
    }

    /// The lines that share the most with a statement, by number.
    private static func best(_ text: String, _ lines: [AskEvidence.Line]) -> [Int] {
        let words = Set(SearchText.tokens(text).map(\.text).filter { $0.count >= 3 && !MeetingQuestion.idle.contains($0) })
        let values = AskNumbers.values(in: text)
        guard words.count >= 2 else { return [] }
        // A question says nothing, however well its words fit.
        return lines.filter { line in parts(line.text).contains { !$0.isAsked } || !words.isDisjoint(with: unsettled.union(["open"])) }.map { line -> (number: Int, score: Int) in
            let said = SearchText.tokens(line.text + " " + (line.hit.speaker ?? "")).map(\.text)
            let shared = words.filter { word in said.contains { alike(word, $0) } }.count
            return (line.number, shared + 2 * values.intersection(AskNumbers.values(in: line.text, all: true)).count)
        }
        .filter { $0.score >= 2 }
        .sorted { ($0.score, $1.number) > ($1.score, $0.number) }
        .map(\.number)
    }

    /// The same thing said again in other words, from the same lines.
    static func repeats(_ statement: AskStatement, _ earlier: AskStatement) -> Bool {
        if statement.text == earlier.text { return true }
        guard Set(statement.sources.map(\.id)).isSubset(of: earlier.sources.map(\.id)),
            AskNumbers.values(in: statement.text).isSubset(of: AskNumbers.values(in: earlier.text))
        else { return false }
        // Another month, another person or a "not" makes it another thing.
        func names(_ text: String) -> Set<String> {
            let utf8 = Array(text.utf8)
            return Set(SearchText.tokens(text).filter { dateWord($0.text) != nil || String(decoding: utf8[$0.start..<$0.end], as: UTF8.self).first?.isUppercase ?? false && $0.start > 0 }.map(\.text))
                .union(SearchText.tokens(text).first.map { [$0.text] } ?? [])
        }
        let (ours, theirs) = (names(statement.text), names(earlier.text))
        guard ours.subtracting(theirs).allSatisfy({ MeetingQuestion.idle.contains($0) || !statement.text.contains($0.capitalized) }), negated(statement.text, asked: true).about == negated(earlier.text, asked: true).about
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
        "discussed", "discussion", "yes", "longer", "confirmed", "believes", "date", "notes", "plan", "planned", "plans",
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
