import Foundation

/// Writes what was dictated the way it is typed: "double dash dry run" as
/// "--dry run", "index dot ts" as "index.ts", "two forty to three forty pm" as
/// "2:40 to 3:40 pm", "new line" as a line break. Rules only, no model.
///
/// A symbol word ("dot", "slash", "comma") is also an ordinary word. It counts
/// only when what stands beside it is itself something one types: a flag, a file
/// ending, a path, an address, a command, a word that says a name is coming. That
/// a word beside it is no plain English is no sign: "we should slash Vercel
/// spending" is about money. A spoken comma or period counts where one can stand
/// and where the sentence does not need the word.
/// In a terminal, an editor or an AI app fewer signs are enough than in prose.
/// When in doubt the words stay: a symbol written as a word is a small
/// annoyance, a word that is gone is not. `--bench ordinary` counts mistakes
/// over a million words nobody dictated as code.
enum SpokenForms {
    enum Place { case prose, code }

    struct Result: Equatable {
        var text: String
        /// What was written here and has to come out of cleanup unchanged.
        var kept: [String] = []
    }

    static func apply(_ text: String, place: Place) -> Result {
        guard text.contains(where: \.isLetter) else { return Result(text: text) }
        var words = text.split(whereSeparator: \.isWhitespace).map { Word(String($0)) }
        var kept: [String] = []
        times(&words)
        digits(&words)
        capitals(&words, place)
        letters(&words)
        addresses(&words, &kept)
        spelled(&words, place, &kept)
        joined(&words, place, &kept)
        cases(&words, &kept)
        marks(&words)
        return Result(text: written(words), kept: kept)
    }

    // MARK: Words

    /// A word with the marks around it, which the speech model adds at pauses.
    struct Word {
        var lead = ""
        var core = ""
        var tail = ""
        /// Written against the next word, or starting a new line.
        var gluesNext = false
        var breaks = 0
        /// The capitals were dictated.
        var isFixed = false
        /// The mark behind it was dictated, not guessed by the speech model.
        var isMarked = false

        init(_ text: String) {
            let opening = Set<Character>("(\"\u{201C}\u{2018}[{")
            let closing = Set<Character>(".,;:!?)\"\u{201D}]}\u{2026}")
            var body = Substring(text)
            while let first = body.first, opening.contains(first) { lead.append(first); body.removeFirst() }
            while let last = body.last, closing.contains(last) { tail = String(last) + tail; body.removeLast() }
            // "a.m." and "p.m." own their last period.
            if tail.hasPrefix("."), ["a.m", "p.m", "e.g", "i.e"].contains(body.lowercased()) { body += "."; tail.removeFirst() }
            core = String(body)
        }

        var plain: String { core.lowercased() }
        /// Ends a sentence, so nothing reaches across it.
        var ends: Bool { tail.contains { ".!?".contains($0) } }
    }

    private static func written(_ words: [Word]) -> String {
        var text = ""
        for (index, word) in words.enumerated() {
            if index > 0, !text.hasSuffix("\n"), !words[index - 1].gluesNext { text += " " }
            if word.breaks > 0 {
                while text.last == " " { text.removeLast() }
                // The comma the model heard in the pause goes, one that was dictated stays.
                if text.last == ",", index > 0, !words[index - 1].isMarked { text.removeLast() }
                text += String(repeating: "\n", count: word.breaks)
                continue
            }
            text += word.lead + word.core + word.tail
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// The word at `index`, or "" across the end of a sentence or of the text.
    private static func word(_ words: [Word], _ index: Int, from: Int) -> String {
        guard words.indices.contains(index) else { return "" }
        let between = index < from ? words[index..<from] : words[from..<index]
        return between.contains(where: \.ends) ? "" : words[index].plain
    }

    private static let articles: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "my", "your", "our", "his", "her", "their", "its", "every", "each", "another",
        "one", "no", "any", "some", "which", "what",
    ]

    // MARK: Times

    private static let halves: Set<String> = ["am", "pm", "a.m.", "p.m.", "a.m", "p.m"]

    /// The speech model writes "2:40 to 3:40 pm" as "240 to 340 pm" and "9:08 a.m." as "9.08 a.m.".
    private static func times(_ words: inout [Word]) {
        for index in words.indices where index > 0 && halves.contains(words[index].plain) && words[index - 1].tail.isEmpty {
            // "We need 100 am I right": not a time.
            if words[index].plain == "am", index + 1 < words.count, words[index].tail.isEmpty, words[index + 1].plain == "i" { continue }
            // "We have 120 PM roles open": a job, not a time.
            let isTimed = index > 1 && ["at", "from", "by", "until", "till", "before", "after", "between", "to", "and", "around", "about", "past"].contains(words[index - 2].plain)
            let follows = index + 1 < words.count && words[index].tail.isEmpty ? words[index + 1].plain : ""
            if !isTimed, !follows.isEmpty, !["on", "to", "and", "or", "until", "till", "in", "at", "for", "tomorrow", "today", "tonight", "central", "eastern",
                "pacific", "mountain", "utc", "est", "pst", "cet", "gmt", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"].contains(follows) { continue }
            guard let last = clock(words[index - 1].core) else { continue }
            words[index - 1].core = last
            var from = index - 2
            if from >= 1, ["to", "and", "until", "till", "-"].contains(words[from].plain) {
                from -= 1
                if halves.contains(words[from].plain), from >= 1 { from -= 1 }
                if words[from].tail.isEmpty, let first = clock(words[from].core) { words[from].core = first }
            }
        }
        // "2 30 p m": letters said apart.
        var index = 0
        while index + 1 < words.count {
            if ["a", "p"].contains(words[index].plain), words[index].tail.isEmpty, words[index + 1].plain == "m",
                index > 0, words[index - 1].core.last?.isNumber == true {
                words[index].core += "m"
                words[index].tail = words[index + 1].tail
                words.remove(at: index + 1)
            }
            index += 1
        }
    }

    /// "240" and "2.40" as "2:40", "730-830" as "7:30-8:30"; nil for anything that is no time of day.
    private static func clock(_ text: String) -> String? {
        let ends = text.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if ends.count == 2, let a = clock(ends[0]), let b = clock(ends[1]) { return a + "-" + b }
        let digits = text.filter(\.isNumber)
        let rest = text.filter { !$0.isNumber }
        guard rest.isEmpty || rest == ".", (3...4).contains(digits.count) else { return nil }
        let minutes = String(digits.suffix(2))
        guard let hour = Int(digits.dropLast(2)), (1...12).contains(hour), Int(minutes)! < 60 else { return nil }
        if rest == ".", !text.hasSuffix("." + minutes) { return nil }
        return "\(hour):\(minutes)"
    }

    // MARK: Digits

    private static let digitNames = [
        "zero": "0", "oh": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7",
        "eight": "8", "nine": "9",
    ]

    /// Three or more digits said one after the other are a number to be typed: "two six three nine".
    private static func digits(_ words: inout [Word]) {
        var index = 0
        while index < words.count {
            // "port fifty four thirty two" and "port eighty eighty".
            if index > 0, ["port", "localhost"].contains(words[index - 1].plain) || index > 1 && words[index - 1].plain == "colon" && words[index - 2].plain == "localhost",
                let (value, length) = port(words[index...]) {
                words[index].core = value
                words[index].tail = words[index + length - 1].tail
                words.removeSubrange(index + 1..<index + length)
                index += 1
                continue
            }
            // "FOIA-eight eight four".
            if let dash = words[index].core.lastIndex(of: "-"), let digit = digitNames[String(words[index].plain.suffix(from: words[index].plain.index(after: words[index].plain.lastIndex(of: "-")!)))],
                words[index].tail.isEmpty, index + 1 < words.count, digitNames[words[index + 1].plain] != nil, dash > words[index].core.startIndex {
                words[index].core = words[index].core[...dash] + digit
                while words[index].tail.isEmpty, index + 1 < words.count, let more = digitNames[words[index + 1].plain] {
                    words[index].core += more
                    words[index].tail = words[index + 1].tail
                    words.remove(at: index + 1)
                }
            }
            var end = index
            while end < words.count, digitNames[words[end].plain] != nil {
                end += 1
                if !words[end - 1].tail.isEmpty { break }
            }
            let names = words[index..<end].map(\.plain)
            if isNumber(names, words, index..<end) {
                words[index].core = names.map { digitNames[$0]! }.joined()
                words[index].tail = words[end - 1].tail
                words.removeSubrange(index + 1..<end)
            }
            index += 1
        }
    }

    private static let tens = [
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17,
        "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80,
        "ninety": 90,
    ]

    /// A port said in pairs or in thousands, and how many words it took.
    private static func port(_ words: ArraySlice<Word>) -> (String, Int)? {
        let names = words.prefix(5).map(\.plain)
        func pair(_ at: Int) -> (value: Int, length: Int)? {
            guard at < names.count else { return nil }
            let halves = names[at].split(separator: "-").map(String.init)
            if halves.count == 2, let ten = tens[halves[0]], let one = digitNames[halves[1]].flatMap({ Int($0) }) { return (ten + one, 1) }
            guard let ten = tens[names[at]] else { return nil }
            if ten >= 20, at + 1 < names.count, let one = digitNames[names[at + 1]].flatMap({ Int($0) }), one > 0 { return (ten + one, 2) }
            return (ten, 1)
        }
        if names.count > 1, names[1] == "thousand", let digit = digitNames[names[0]].flatMap({ Int($0) }), digit > 0 {
            if names.count > 2, let one = digitNames[names[2]].flatMap({ Int($0) }), words[words.startIndex + 1].tail.isEmpty { return (String(digit * 1000 + one), 3) }
            return (String(digit * 1000), 2)
        }
        guard let first = pair(0), let second = pair(first.length) else { return nil }
        return (String(format: "%d%02d", first.value, second.value), first.length + second.length)
    }

    /// Words that say a number is read out digit by digit.
    private static let numberCues: Set<String> = [
        "extension", "ext", "number", "code", "pin", "id", "ticket", "case", "order", "account", "phone", "line", "zip", "postcode", "dial", "call",
        "invoice", "serial", "room", "suite", "badge", "flight", "gate", "issue", "error", "status", "year", "version",
    ]

    /// Digits said one after the other are one number only where a number is
    /// read out. "We won five three two weeks ago" has three.
    private static func isNumber(_ names: [String], _ words: [Word], _ range: Range<Int>) -> Bool {
        guard names.count >= 2, names.first != "oh" else { return false }
        let before = (1...3).map { word(words, range.lowerBound - $0, from: range.lowerBound) }
        // "dash four three eight", inside something with symbols.
        // "A week dash two three days at most" has two.
        let after = words[range.upperBound - 1].tail.isEmpty ? word(words, range.upperBound, from: range.upperBound - 1) : ""
        if units.contains(after) { return false }
        if ["dash", "slash", "underscore"].contains(before[0]), words[range.lowerBound - 1].tail.isEmpty { return true }
        guard names.count >= 3, before.contains(where: numberCues.contains) else { return false }
        let values = names.compactMap { digitNames[$0].flatMap { Int($0) } }
        let steps = zip(values.dropFirst(), values).map { $0 - $1 }
        // "Line one two three" counts, up or down.
        for step in [1, -1] where steps.filter({ $0 == step }).count * 3 >= steps.count * 2 { return false }
        return true
    }
    private static let units: Set<String> = [
        "point", "hundred", "thousand", "million", "billion", "ten", "percent", "times", "weeks", "days", "hours", "minutes", "months", "years",
        "people", "points", "of", "or",
    ]

    // MARK: Capitals

    /// "All caps database underscore URL". Only with an underscore behind the first
    /// word: "write it in all caps" and "no all caps titles" are about capitals.
    private static func capitals(_ words: inout [Word], _ place: Place) {
        var index = 0
        while index + 4 < words.count {
            guard words[index].plain == "all", ["caps", "cap"].contains(words[index + 1].plain), words[index + 3].plain == "underscore",
                words[index + 2].tail.isEmpty || words[index + 2].tail == ",", !small.contains(words[index + 4].plain)
            else { index += 1; continue }
            var last = index + 2
            while last + 2 < words.count, words[last].tail.isEmpty || words[last].tail == ",", words[last + 1].plain == "underscore" { last += 2 }
            for each in index + 2...last where !isSymbol(words[each].plain) {
                words[each].core = words[each].core.uppercased()
                words[each].isFixed = true
                if each < last { words[each].tail = "" }
            }
            words.removeSubrange(index...index + 1)
            index = last - 1
        }
    }

    // MARK: Letters said apart

    /// "index dot t s" and "dot git ignore": the ending is one word.
    private static func letters(_ words: inout [Word]) {
        var index = 0
        while index + 1 < words.count {
            defer { index += 1 }
            // "index.t s": the model joined the first letter by itself.
            if words[index].core.dropLast().last == ".", words[index].tail.isEmpty {
                let first = words[index].plain.suffix(1)
                let more = words[(index + 1)...].prefix(2).prefix { $0.core.count == 1 }.map(\.plain)
                if let length = (0..<more.count).reversed().first(where: { endings.contains(first + more[...$0].joined()) }) {
                    words[index].core = words[index].core.dropLast() + first + more[...length].joined()
                    words[index].tail = words[index + 1 + length].tail
                    words.removeSubrange(index + 1...index + 1 + length)
                }
                continue
            }
            guard words[index].plain == "dot", words[index].tail.isEmpty else { continue }
            if index + 2 < words.count, words[index + 1].plain == "git", words[index + 2].plain == "ignore", words[index + 1].tail.isEmpty {
                words[index + 1].core = "gitignore"
                words[index + 1].tail = words[index + 2].tail
                words.remove(at: index + 2)
                continue
            }
            var end = index + 1
            var ending = ""
            while end < words.count, end < index + 5, words[end].core.count == 1, words[end].core.first!.isLetter {
                ending += words[end].plain
                end += 1
                if !words[end - 1].tail.isEmpty { break }
            }
            guard ending.count > 1, endings.contains(ending) else { continue }
            words[index + 1].core = ending
            words[index + 1].tail = words[end - 1].tail
            words.removeSubrange(index + 2..<end)
        }
    }

    // MARK: Spelled words

    /// "K, R, A, F, T", "K-R-A-F-T" and "K R A F T" are one word that somebody
    /// spells. Letters that count ("A, B, C"), a choice ("option A, B or D") and
    /// abbreviations stay as they were heard.
    private static func spelled(_ words: inout [Word], _ place: Place, _ kept: inout [String]) {
        var index = 0
        while index < words.count {
            defer { index += 1 }
            guard pieces(words[index]) != nil else { continue }
            var end = index
            var letters: [String] = []
            while end < words.count, let more = pieces(words[end]) {
                letters += more
                end += 1
                // A period between letters is a pause: "K. R. A." The mark at the end ends it.
                if !["", ",", "."].contains(words[end - 1].tail) { break }
            }
            var start = index
            let before = (1...5).map { word(words, start - $0, from: start) }
            let isCued = before.contains(where: spellingCues.contains)
            // "Then I, K R A F T" and "a K R A F T": a word of the sentence, unless a spelling was announced.
            if words[start].core == "a" || ["A", "I"].contains(words[start].core) && !isCued {
                letters.removeFirst()
                start += 1
            }
            // "K R A F T I think".
            if end - start > 1, end < words.count, words[end - 1].tail != ",", words[end - 1].core == "a" || words[end - 1].core == "I" && afterI.contains(words[end].plain) {
                letters.removeLast()
                end -= 1
            }
            let next = end < words.count ? words[end].plain : ""
            defer { index = max(index, end - 1) }
            guard letters.count >= 3, isSpelling(letters, before: before, next: next, isLetterAfter: end + 1 < words.count && words[end + 1].core.count == 1),
                isCued || place == .code || letters.count >= 4 else { continue }
            let joined = letters.joined()
            // As it is written next to it, as a name where one is given, and else in capitals.
            let near = (words[max(0, start - 8)..<start] + words[end..<min(words.count, end + 8)]).first { $0.plain == joined.lowercased() }?.core
            words[start].core = near ?? (before.contains(where: givenNameCues.contains) ? joined.prefix(1) + joined.dropFirst().lowercased() : joined)
            words[start].tail = words[end - 1].tail
            words.removeSubrange(start + 1..<end)
            kept.append(words[start].core)
            index = start
            end = start + 1
        }
    }

    /// The letters of "K" or "K-R-A", or nil for a word.
    private static func pieces(_ word: Word) -> [String]? {
        guard word.lead.isEmpty || word.core.count == 1 else { return nil }
        let parts = word.core.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ $0.count == 1 && $0.first!.isLetter && $0.first!.isASCII && ($0.first!.isUppercase || word.core == "a") }) else { return nil }
        return parts
    }

    private static func isSpelling(_ letters: [String], before: [String], next: String, isLetterAfter: Bool) -> Bool {
        let values = letters.map { Int($0.unicodeScalars.first!.value) }
        let steps = zip(values.dropFirst(), values).map { $0 - $1 }
        // "A, B, C", "X, Y, Z", and somebody who stumbles: "S, S, S".
        for step in [1, -1, 0] where steps.filter({ $0 == step }).count * 3 >= steps.count * 2 { return false }
        // "A, C, F and G".
        if ["and", "or", "to", "versus", "vs"].contains(next), isLetterAfter { return false }
        if before.prefix(2).contains(where: choiceCues.contains) { return false }
        return !abbreviations.contains(letters.joined())
    }

    private static let spellingCues: Set<String> = ["spell", "spelled", "spelt", "spelling", "spells", "name", "named", "called", "surname", "letters", "ticket", "code", "username"]
    private static let givenNameCues: Set<String> = ["name", "named", "surname"]
    private static let choiceCues: Set<String> = [
        "option", "options", "point", "points", "column", "columns", "group", "groups", "plan", "plans", "grade", "grades", "vitamin", "vitamins", "variant",
        "variants", "answer", "answers", "team", "teams", "key", "keys", "button", "buttons", "version", "versions", "part", "parts", "section", "sections",
        "either", "row", "rows", "class", "classes", "type", "types", "item", "items", "chord", "chords", "note", "notes",
    ]
    private static let afterI: Set<String> = [
        "think", "am", "was", "want", "have", "had", "need", "guess", "mean", "would", "will", "can", "could", "don't", "didn't", "believe", "know", "see",
        "said", "say", "just", "also", "should", "wrote", "told", "asked", "hope", "like", "got", "get", "do", "did",
    ]
    /// The speech model writes most of these as one word already. When it does not, they are no word somebody spells.
    private static let abbreviations = Set("""
        USA UAE FBI CIA NSA NBA NFL NHL MLB BBC CNN NBC ABC CBS HBO IBM AMD SAP BMW KFC UPS USB DVD LCD LED CRT RSI PDF CSV XML SQL CSS PHP HTML HTTP JSON
        API SDK CLI GUI IDE URL URI DNS VPN TCP UDP SSH TLS SSL FTP CPU GPU RAM SSD HDD AWS GCP MCP LLM PDA GPS SMS MMS SIM VCR FAQ CEO CTO CFO COO CMO CRM ERP
        KPI ROI SEO UK EU GDP PHD MBA DIY ETA FYI ASAP TBD TBA RSVP ATM PIN VAT IRS DOB PTO HR QA UX UI PR CI CD OCR ASR TTS NLP RGB NTSC PAL SOS ISO IEEE AMI
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    // MARK: Mail addresses

    /// Words that say somebody's address is coming. Without one, "we talked to
    /// someone at vercel.com" is about a person at a company.
    private static let mailWords: Set<String> = [
        "email", "emails", "e-mail", "mail", "address", "cc", "bcc", "write", "send", "forward", "reply", "contact", "reach", "invite", "account", "login",
        "username", "inbox", "sender", "recipient",
    ]
    /// Mailboxes that belong to nobody in particular, and are no way to speak of a person.
    private static let mailboxes: Set<String> = [
        "support", "info", "hello", "sales", "contact", "help", "billing", "admin", "office", "jobs", "careers", "press", "legal", "security", "privacy",
        "feedback", "noreply", "no-reply", "orders", "returns", "invoices", "accounts", "postmaster", "abuse", "webmaster",
    ]

    /// Whether the words from `start` to the "at" are a mailbox and nothing else.
    /// Spelled letters, a dot or an underscore make one. For the rest the sentence
    /// has to give the address: "I got an email from Ben at stripe.com" names a person.
    private static func isMailbox(_ words: [Word], _ range: Range<Int>) -> Bool {
        let part = Array(words[range])
        let name = part.map(\.plain).joined()
        guard !small.contains(part.last!.plain), !name.contains("'"), !name.contains("/") else { return false }
        let before = (1...8).map { word(words, range.lowerBound - $0, from: range.lowerBound) }
        // "My email is ben at example.com".
        if before[0] == "is", ["email", "address", "mail", "e-mail", "mailbox"].contains(before[1]) { return true }
        let isGiven = ["to", "cc", "bcc", "email", "mail", "write"].contains(before[0]) && (before.contains(where: mailWords.contains))
        if part.count == 1, mailboxes.contains(name) { return isGiven }
        // "We use Node.js at example.com" and "the U.S. at".
        let symbols = part.count > 1 && part.dropFirst().contains { ["dot", "underscore"].contains($0.plain) }
        let core = part.last!.core
        if symbols || core.contains("_") || core.contains(".") && !hasEnding(core) && core != core.uppercased() { return true }
        if part.flatMap({ $0.core.split(separator: "-") }).filter({ $0.count == 1 }).count >= 2 { return true }
        // A hyphen, a plus, a digit or one letter are in ordinary names too: "my co-founder", "Marek plus Ben", "group A folks".
        let isOwned = articles.contains(before[0]) || articles.contains(before[1])
        let first = part[0].core
        let isMade = part.count > 1 || first.contains("-") || first.contains(where: \.isNumber) && first.contains(where: \.isLetter)
        return isMade && !isOwned && isGiven && first == first.lowercased() && !["co-", "ex-", "vice-"].contains(where: name.hasPrefix) && !English.isPlain(name)
    }

    /// "jane dot doe at example dot com" and "J A N E at example.com".
    private static func addresses(_ words: inout [Word], _ kept: inout [String]) {
        var at = 1
        while at + 1 < words.count {
            defer { at += 1 }
            guard words[at].plain == "at", words[at].tail.isEmpty, words[at - 1].tail.isEmpty else { continue }
            // The domain: names and dots up to an ending, with no path in between.
            var domain = ""
            var end = at + 1
            var isAddress = false
            while end < words.count, end < at + 10 {
                let word = words[end].plain
                if small.contains(word) || ["slash", "colon", "http", "https", "underscore"].contains(word) || word.contains("/") { break }
                if word == "dot" { domain += "." } else if word == "dash" { domain += "-" } else {
                    domain += respelled[word] == "org" ? "org" : word
                    let more = end + 1 < words.count && words[end].tail.isEmpty && ["dot", "dash"].contains(words[end + 1].plain)
                    if !more, domain.contains("."), let last = domain.split(separator: ".").last, tops.contains(String(last)) {
                        isAddress = end + 1 >= words.count || !words[end].tail.isEmpty || words[end + 1].plain != "slash"
                        break
                    }
                }
                if !words[end].tail.isEmpty { break }
                end += 1
            }
            guard isAddress else { continue }
            // The name: back over spelled letters and symbols.
            var start = at - 1
            var isSpelled = words[start].core.contains { "._+-".contains($0) } || words[start].core.count == 1
            while start > 0, words[start - 1].tail.isEmpty {
                let word = words[start - 1]
                // "I" and "a" are words, unless letters are being spelled around them.
                let isSpelling = words[start].core.count == 1 || start >= 2 && words[start - 2].core.count == 1 && words[start - 2].plain != "a" && words[start - 2].plain != "i"
                let isLetter = word.core.count == 1 && word.core.first!.isLetter && (word.plain != "a" && word.plain != "i" || word.core == word.core.uppercased() && isSpelling)
                let isPiece = word.core.count <= 5 && word.core == word.core.uppercased() && word.core.contains(where: \.isLetter) && !mailWords.contains(word.plain) && !["to", "is", "from", "me"].contains(word.plain)
                if ["dot", "dash", "underscore", "plus"].contains(word.plain), start >= 2 {
                    start -= 2
                    isSpelled = true
                } else if isLetter && (words[start].core.count <= 5 || isSpelled) || isPiece && isSpelled {
                    start -= 1
                    isSpelled = true
                } else {
                    break
                }
            }
            guard isMailbox(words, start..<at) else { continue }
            let name = words[start..<at].map { word in ["dot": ".", "dash": "-", "underscore": "_", "plus": "+"][word.plain] ?? word.plain }.joined()
            var whole = Word("")
            whole.lead = words[start].lead
            whole.core = name + "@" + domain
            whole.tail = words[end].tail
            words.replaceSubrange(start...end, with: [whole])
            kept.append(whole.core)
            at = start + 1
        }
    }

    // MARK: Symbols

    private static let symbols: [String: String] = [
        "slash": "/", "backslash": "\\", "underscore": "_", "dot": ".", "dash": "-", "hyphen": "-", "plus": "+", "equals": "=",
        "colon": ":", "tilde": "~",
    ]
    private static func isSymbol(_ word: String) -> Bool { symbols[word] != nil }

    /// Words that are never a part of a name with a symbol in it.
    private static let small: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "of", "to", "in", "on", "for", "from", "with", "and", "or", "but", "is",
        "are", "was", "were", "be", "it", "its", "as", "by", "if", "so", "than", "then", "because", "my", "your", "our", "his",
        "her", "their", "i", "we", "you", "they", "he", "she", "at", "not", "every", "each", "no", "any", "some", "one's",
        "uh", "um", "er", "erm", "ah", "mm", "hmm", "like", "about", "when", "where", "what", "which", "who", "how", "why", "while", "there", "here",
    ]

    private static let tops: Set<String> = [
        "com", "org", "net", "io", "dev", "ai", "app", "co", "uk", "edu", "gov", "eu", "de", "fr", "it", "es", "nl", "us", "ca", "me",
        "local", "xyz", "tv", "info", "sh",
    ]
    private static let endings: Set<String> = tops.union([
        "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "swift", "rs", "go", "rb", "java", "kt", "cpp", "hpp", "json", "yaml", "yml", "toml",
        "md", "mdx", "txt", "csv", "tsv", "xlsx", "pdf", "png", "jpg", "jpeg", "svg", "gif", "html", "css", "scss", "sql", "env",
        "lock", "log", "zip", "vue", "ipynb", "plist", "xml", "conf", "ini", "parquet", "wav", "mp3", "docx", "gitignore",
    ])
    /// The speech model writes these in capitals, but in paths and flags they are not.
    private static let lowered: Set<String> = ["api", "url", "id", "ui", "db", "sql", "css", "html", "json", "http", "https", "cli", "app", "ci"]
    private static let hidden: Set<String> = ["env", "gitignore", "git", "github", "zshrc", "claude", "vscode"]
    /// How the speech model writes some endings.
    private static let respelled = ["pie": "py", "pi": "py", "jason": "json", "orge": "org", "gamma": "yaml", "yamel": "yaml", "pnt": "png"]

    /// Whether `text` ends like an address or a file: "example.com", "yaml".
    private static func hasEnding(_ text: String) -> Bool {
        let last = text.lowercased().split(separator: ".").last.map(String.init) ?? ""
        return endings.contains(last) || respelled[last] != nil
    }

    /// "index.ts" and "plan.swift", but not "vercel.com": the ending of a file, or nil.
    static func fileEnding(_ word: String) -> String? {
        let bare = word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"()'\u{201C}\u{201D}"))
        guard let dot = bare.lastIndex(of: "."), dot > bare.startIndex else { return nil }
        let ending = String(bare[bare.index(after: dot)...])
        return endings.contains(ending) && !tops.contains(ending) ? ending : nil
    }

    /// Whether a file ending is said from `index` on: "dot ts", "dot t s", and "t s" behind "index.".
    static func saysFileEnding(_ words: [String], _ index: Int) -> Bool {
        guard index + 1 < words.count, words[index].lowercased() == "dot" else { return false }
        let marks = CharacterSet(charactersIn: ".,;:!?\"()")
        let next = words[index + 1].lowercased().trimmingCharacters(in: marks)
        let right = respelled[next] ?? next
        if endings.contains(right), !tops.contains(right) { return true }
        let spelled = words[(index + 1)...].prefix(4).map { $0.lowercased().trimmingCharacters(in: marks) }.prefix { $0.count == 1 }
        return (2...4).contains { $0 <= spelled.count && endings.subtracting(tops).contains(spelled.prefix($0).joined()) }
    }

    private static func joined(_ words: inout [Word], _ place: Place, _ kept: inout [String]) {
        // "double dash", "dash dash" and "double-timeout equals" are flags, wherever they are said.
        var index = 0
        while index < words.count {
            var length = dashes(words, index)
            if length > 0 {
                // Said twice: "npm run build -- --watch", and else one flag heard twice.
                let second = dashes(words, index + length)
                let isTwice = second > 0
                if isTwice { length += second }
                if dashes(words, index + length) == 0, isFlag(words, index, name: index + length) {
                    let isPassedOn = isTwice && (1...8).contains { ["npm", "pnpm", "yarn", "cargo", "bun"].contains(word(words, index - $0, from: index)) }
                    words[index].core = "--"
                    words[index].tail = ""
                    words.removeSubrange(index + 1..<index + length)
                    if isPassedOn {
                        // A word of its own, which no chain begins with.
                        words[index].core = "--"
                        words[index].isFixed = true
                        words.insert(Word("--"), at: index + 1)
                        kept.append("--")
                        index += 1
                    }
                } else {
                    // A thing that is talked about: "fix the double dash problem".
                    index += length
                    continue
                }
            } else if place == .code, words[index].plain.hasPrefix("double-"), words[index].tail.isEmpty, index + 2 < words.count,
                words[index + 1].plain == "equals" || words[index].plain == "double-dry" && words[index + 1].plain == "dash", !small.contains(words[index + 2].plain) {
                // The model swallowed the "dash" of "double dash timeout equals". Alone, "double-paste" is a word.
                words[index].core = "--" + words[index].core.dropFirst(7)
            }
            if place == .code, index + 1 < words.count, words[index].tail.isEmpty {
                if words[index].plain == "dot", words[index + 1].plain == "dot", Self.word(words, index - 1, from: index) == "cd" || Self.word(words, index + 2, from: index + 1) == "slash" {
                    words[index].core = ".."
                    words[index].tail = words[index + 1].tail
                    words.remove(at: index + 1)
                } else if words[index].plain == "plus", index > 0, words[index - 1].plain == "chmod" {
                    words[index].core = "+"
                    words[index].gluesNext = true
                }
            }
            index += 1
        }
        index = 0
        while index < words.count {
            if !(words[index].core == "--" && words[index].isFixed), let length = chain(at: index, in: words, place), isTyped(words, index..<index + length, place) {
                let part = Array(words[index..<index + length])
                let text = write(part, place)
                var whole = Word("")
                whole.lead = part[0].lead
                whole.core = text
                whole.tail = part.last!.tail
                words.replaceSubrange(index..<index + length, with: [whole])
                kept.append(contentsOf: text.split(separator: " ").map(String.init).filter { $0.contains { !$0.isLetter && !$0.isNumber } })
            }
            index += 1
        }
    }

    /// How many words from `start` on belong to one thing typed with symbols, or nil.
    private static func chain(at start: Int, in words: [Word], _ place: Place) -> Int? {
        let first = words[start].plain
        var index = start
        var used = 0
        var strong = false
        var slashes = 0
        // A file or an address is complete: "open index dot ts dash it is broken".
        var isEnded = false
        // One dash alone proves nothing about the words behind it.
        var isDashed = false
        var isNamed: Bool { strong && !isDashed }
        // A flag, an option or a hidden file starts with its symbol.
        if first == "--" || first == "tilde" && start + 1 < words.count && words[start + 1].plain == "slash" {
            guard start + 1 < words.count, words[start].tail.isEmpty else { return nil }
            strong = true
            used += 1
            index += first == "--" ? 1 : 0
        } else if first == "dash" || first == "hyphen" {
            return place == .code && isOption(words, start) ? 2 : nil
        } else if first == "dot" || first == "slash" {
            guard start + 1 < words.count, words[start].tail.isEmpty else { return nil }
            let name = words[start + 1].plain
            let isHidden = first == "dot" && Self.hidden.contains(name)
            guard isHidden || first == "slash" && place == .code && !small.contains(name) && !isSymbol(name) && isSlashCommand(words, start) else { return nil }
            strong = true
            used += 1
            index += 1
        } else if isSymbol(first) || small.contains(first) && first != "i" {
            return nil
        }
        // name symbol name symbol name
        while index + 2 < words.count || index + 1 < words.count {
            guard words[index].tail.isEmpty || words[index].tail == "," && ["http", "https"].contains(words[index].plain)
                || words[index].tail == "," && place == .code && isPlainJoin(words, index + 1),
                !words[index].ends else { break }
            var at = index + 1
            // A name heard as two words between two symbols: "signal post dot example".
            if used > 0, isNamed || slashes > 0, place == .code || slashes > 0, at + 1 < words.count, !isSymbol(words[at].plain), !small.contains(words[at].plain),
                words[at].tail.isEmpty, ["dot", "slash", "underscore"].contains(words[at + 1].plain), used >= 1, words[index].plain != "--" {
                if words[start].plain != "--" || used > 1 { at += 1 }
            }
            guard at < words.count, isSymbol(words[at].plain), words[at].tail.isEmpty, at + 1 < words.count else { break }
            let name = words[index].plain
            let wasEnded = isEnded || name.contains(".") && hasEnding(name)
            isEnded = false
            var next = at + 1
            var nextName = words[next].plain
            switch words[at].plain {
            case "underscore":
                strong = true
            case "colon":
                // "https colon slash slash" or "localhost colon 3000".
                if at + 2 < words.count, nextName == "slash", words[at + 2].plain == "slash" {
                    strong = true
                    slashes += 1
                    next = at + 3
                    guard next < words.count else { return nil }
                    nextName = words[next].plain
                } else if name == "localhost" || name.hasSuffix(".1"), nextName.allSatisfy(\.isNumber) {
                    strong = true
                } else {
                    return finish(start, index, used, strong, words, place)
                }
            case "slash":
                slashes += 1
                if isSymbol(nextName) || small.contains(nextName) && !(name == "and" && nextName == "or") { return finish(start, index, used, strong, words, place) }
                strong = true
            case "dot":
                // "Add dot gitignore": a file of its own.
                if used == 0, Self.hidden.contains(nextName), nextName != "env" || English.isPlain(name) {
                    return finish(start, index, used, strong, words, place)
                }
                isEnded = hasEnding(nextName)
                if hasEnding(nextName) && nextName != "it" && nextName != "me" && nextName != "us" || used > 0 && strong {
                    strong = true
                } else if place == .code, !small.contains(nextName), !small.contains(name) {
                    strong = true
                } else if next + 2 < words.count, words[next + 1].plain == "dot" {
                    strong = strong || hasEnding(words[next + 2].plain)
                } else if nextName.first?.isNumber == true || digitNames[nextName] != nil, name.last?.isNumber == true || digitNames[name] != nil {
                    strong = true
                } else {
                    return finish(start, index, used, strong, words, place)
                }
            case "dash", "hyphen":
                guard place == .code || strong, !wasEnded, !small.contains(nextName), !small.contains(name) else { return finish(start, index, used, strong, words, place) }
                // "commit dash m": an option of its own, not a part of the name.
                if nextName.count == 1, nextName.first!.isLetter, slashes == 0 && !strong || hasEnding(name) { return finish(start, index, used, strong, words, place) }
                isDashed = !strong
                strong = strong || place == .code
            case "plus":
                guard strong || next + 1 < words.count && words[next + 1].plain == "at" else { return finish(start, index, used, strong, words, place) }
            case "equals":
                guard first == "--" || words[start].plain.hasPrefix("--")
                    || place == .code && words[start..<index].contains(where: { $0.plain == "underscore" }) || name.contains("_") && place == .code
                else { return finish(start, index, used, strong, words, place) }
            default:
                return finish(start, index, used, strong, words, place)
            }
            used += 1
            index = next
        }
        return finish(start, index, used, strong, words, place)
    }

    // MARK: Signs that something typed is meant

    /// Programs. What follows them is a command line, not a sentence.
    private static let programs: Set<String> = [
        "git", "docker", "npm", "pnpm", "yarn", "npx", "bun", "node", "python", "pip", "ls", "rm", "cp", "mv", "cat", "grep", "curl", "ssh", "scp", "tar",
        "chmod", "chown", "sudo", "cargo", "xcodebuild", "brew", "kubectl", "helm", "terraform", "psql", "pytest", "sed", "awk", "rsync", "ffmpeg", "eslint",
        "vitest", "jest", "tsc", "uv", "gh", "wrangler", "uvicorn", "systemctl", "journalctl", "make",
    ]
    /// Verbs a command line begins with, besides the programs.
    private static let runners: Set<String> = ["run", "rerun", "type", "enter", "invoke", "execute"]

    /// Whether the words before `index` are a command line: a program, and since
    /// then only words that a command may have. "Git status dash works" has no
    /// article either, so what follows still has to be typed itself.
    private static func isCommandLine(_ words: [Word], before index: Int) -> Bool {
        for back in 1...10 {
            let one = word(words, index - back, from: index)
            if one.isEmpty || articles.contains(one) || ["i", "we", "you", "they", "he", "she", "it", "is", "are", "was", "and", "but", "so", "because"].contains(one) { return false }
            if programs.contains(one) { return true }
        }
        return false
    }

    private static func isPathLike(_ text: String) -> Bool {
        text.count > 1 && (text.hasPrefix("-") || text.contains("/") || text.contains("_") || text.contains(".") && hasEnding(text))
    }

    /// What stands behind a name in a sentence: "SQL dash is slow", "Redis dash we use it".
    private static let sentenceWords: Set<String> = [
        "is", "are", "was", "were", "has", "have", "had", "does", "do", "did", "will", "would", "can", "could", "should", "it", "them", "me", "us", "you", "i", "we", "they",
    ]

    /// "commit dash m" and not "plan dash b": a command stands before the option.
    private static func isOption(_ words: [Word], _ index: Int) -> Bool {
        guard index > 0, index + 1 < words.count, words[index].tail.isEmpty else { return false }
        let option = words[index + 1].plain
        let isLetter = option.count == 1 && option.first!.isLetter && option != "i" && option != "a"
        guard isLetter || option == "a" && words[index + 1].core == "A" || ["rf", "la", "al", "lh", "vv", "xe", "fr", "nc", "sl", "ti", "pr"].contains(option) else { return false }
        let before = word(words, index - 1, from: index)
        guard !before.isEmpty, !sentenceWords.contains(words[index + 1].tail.isEmpty ? word(words, index + 2, from: index + 1) : "") else { return false }
        return isPathLike(before) || isCommandLine(words, before: index)
    }

    // MARK: Flags

    /// How many words at `index` say two dashes: "double-dash", "double dash", "dash dash". 0 for none.
    private static func dashes(_ words: [Word], _ index: Int) -> Int {
        guard index < words.count else { return 0 }
        if words[index].plain == "double-dash", words[index].tail.isEmpty { return 1 }
        guard index + 1 < words.count, ["double", "dash"].contains(words[index].plain), words[index].tail.isEmpty,
            words[index + 1].plain == "dash", words[index + 1].tail.isEmpty else { return 0 }
        return 2
    }

    /// Flags that many programs have.
    private static let flags: Set<String> = [
        "help", "version", "verbose", "quiet", "silent", "force", "watch", "short", "strict", "debug", "dry", "no", "global", "save", "recursive", "yes", "json",
        "output", "input", "config", "env", "port", "host", "name", "file", "path", "target", "release", "prod", "production", "dev", "test", "tests", "filter", "grep",
        "coverage", "update", "fix", "check", "write", "amend", "rebase", "squash", "hard", "soft", "cached", "staged", "stat", "graph", "oneline", "detach",
        "build", "rm", "volumes", "tail", "follow", "since", "until", "limit", "user", "password", "token", "region", "profile", "project", "workspace",
        "headless", "headed", "ui", "parallel", "timeout", "retries", "format", "template", "typescript", "ignore", "exclude", "include", "only", "skip", "clean",
        "prune", "delete", "set", "unset", "list", "show", "namespace", "context", "replicas", "image", "tag", "push", "pull", "draft", "title", "body",
        "base", "head", "allow", "with", "without", "down", "run", "max", "min", "legacy", "frozen", "locked", "log", "level", "turbo", "experimental", "inspect",
    ]
    /// Verbs that ask for a flag: "add double dash verbose".
    private static let asking: Set<String> = ["add", "adding", "use", "using", "pass", "passing", "with", "include", "includes", "including", "append", "want", "try", "and", "or", "then"]
    private static let flagNouns: Set<String> = ["flag", "flags", "option", "options", "switch", "argument", "parameter"]

    /// Whether the word at `name` is a flag. "Fix the double dash problem" and
    /// "add a double dash before it" speak about the two dashes.
    private static func isFlag(_ words: [Word], _ index: Int, name: Int) -> Bool {
        guard name < words.count else { return false }
        let first = words[name].plain
        let isLast = !words[name].tail.isEmpty
        guard first.first?.isLetter == true, !["em", "en"].contains(first), !first.hasPrefix("double"), !small.contains(first) || ["no", "with"].contains(first), !isSymbol(first) else { return false }
        let next = isLast ? "" : word(words, name + 1, from: name)
        let second = next.isEmpty || !words[name + 1].tail.isEmpty ? "" : word(words, name + 2, from: name)
        let isLong = next == "dash" && !second.isEmpty && !small.contains(second) && !isSymbol(second) || first.contains("-") && !English.isPlain(first)
        if next == "equals" || flagNouns.contains(next) { return true }
        let before = (1...3).map { word(words, index - $0, from: index) }
        let isKnown = flags.contains(first) || first.contains("-") && flags.contains(first.split(separator: "-").first.map(String.init) ?? "")
        // "no" and "with" begin a flag only when it goes on: "no dash verify".
        if ["no", "with"].contains(first), !isLong { return false }
        // Behind an article or its adjective two dashes are a thing, unless a whole flag is said.
        if before.prefix(2).contains(where: articles.contains) || before[0] == "is" || before[0] == "are" { return isLong && isKnown }
        if isLong { return true }
        let isLine = isCommandLine(words, before: index) || isPathLike(before[0]) || before[1] == "dot" && hasEnding(before[0])
        return isLine || isKnown && (before[0].isEmpty || asking.contains(before[0]) || runners.contains(before[0]))
    }

    /// What Claude Code and others know after a slash.
    private static let slashCommands: Set<String> = [
        "clear", "compact", "config", "context", "cost", "doctor", "export", "help", "hooks", "init", "login", "logout", "loop", "mcp", "memory", "model",
        "permissions", "plan", "resume", "review", "simplify", "status", "usage", "vim", "agents", "goal", "fast", "effort", "remind",
    ]
    /// Those that somebody may want to cut: "slash cost by half".
    private static let cuttable: Set<String> = ["context", "cost", "memory", "usage", "export", "permissions", "agents", "effort", "config", "model"]
    private static let roots: Set<String> = ["etc", "usr", "var", "tmp", "home", "users", "opt", "bin", "dev", "api", "app", "library", "applications", "mnt", "srv", "proc"]

    /// "Run slash compact", but not "we have to slash prices".
    private static func isSlashCommand(_ words: [Word], _ index: Int) -> Bool {
        let name = words[index + 1].plain
        let before = word(words, index - 1, from: index)
        // A path from the root: "slash etc slash hosts".
        if roots.contains(name), index + 3 < words.count, words[index + 1].tail.isEmpty, words[index + 2].plain == "slash", !small.contains(words[index + 3].plain) { return true }
        let isAsked = runners.contains(before) || ["use", "using", "try", "called", "via", "do"].contains(before)
        // Said on its own at the start: "slash review the last commit".
        if slashCommands.contains(name) { return isAsked || before.isEmpty && (!cuttable.contains(name) || !words[index + 1].tail.isEmpty || index + 2 == words.count) }
        return runners.contains(before) && !English.isPlain(name)
    }

    /// Words next to a name that say it is one.
    private static let nameCues: Set<String> = [
        "file", "files", "folder", "directory", "branch", "path", "endpoint", "route", "package", "module", "script", "component", "class", "function",
        "method", "variable", "column", "table", "field", "key", "flag", "option", "command", "repo", "repository", "import", "cd", "open", "run", "called",
        "named", "env", "url", "domain", "website", "site", "www", "visit",
    ]
    /// Those that a name follows and nothing else: "install date dash fns".
    private static let naming: Set<String> = ["called", "named", "install", "import", "checkout", "cd", "clone", "npx", "uninstall"]
    /// Endings that are also words, or part of a sentence behind a name: "the Slack dot goes".
    private static let plainEndings: Set<String> = [
        "app", "net", "me", "us", "it", "go", "log", "lock", "local", "info", "swift", "java", "sh", "env", "zip", "co", "de", "es", "ca", "fr", "nl", "vue", "conf", "ini", "io", "ai", "uk",
    ]
    /// Of those, the ones nobody says behind a name unless it is an address.
    private static let addressEndings: Set<String> = ["app", "net", "sh", "co", "io", "ai", "uk", "vue", "conf", "ini", "env", "ca", "nl", "fr"]
    /// Where paths and branches begin.
    private static let folders: Set<String> = [
        "src", "source", "lib", "app", "apps", "api", "docs", "doc", "test", "tests", "scripts", "script", "bin", "components", "component", "public", "assets",
        "packages", "config", "feature", "features", "hotfix", "bugfix", "fix", "chore", "release", "origin", "build", "dist", "pages", "routes", "hooks", "utils",
        "styles", "models", "views", "migrations", "node_modules", "home", "tmp", "etc", "var", "deploy", "svc", "pod",
    ]
    /// Pieces that end the name of a column or a variable.
    private static let pieces: Set<String> = ["id", "ids", "uuid", "url", "uri", "api", "token", "str", "num", "idx", "tmp", "name", "ptr", "args", "kwargs", "params", "config"]
    private static let modals: Set<String> = [
        "will", "would", "can", "could", "should", "must", "may", "might", "really", "also", "only", "just", "again", "further", "clearly", "to", "don't",
        "doesn't", "didn't", "let", "please", "always", "never", "strongly", "simply", "even", "do", "does", "did", "cannot", "won't", "shall", "help", "helps",
        "maybe", "now", "then", "today", "tomorrow",
    ]
    /// "Did Marek slash the budget": the verb comes later.
    private static let helpers: Set<String> = ["will", "would", "can", "could", "should", "must", "may", "might", "do", "does", "did", "let", "don't", "didn't", "doesn't", "won't", "shall"]

    /// Whether the chain in `range` is something typed. It has to show it by
    /// itself: an ending, a path, digits, a word that says a name is coming.
    private static func isTyped(_ words: [Word], _ range: Range<Int>, _ place: Place) -> Bool {
        let part = Array(words[range])
        guard let first = part.first, part.count > 1 else { return false }
        // Flags, options, hidden files, slash commands and home paths were looked at when the chain began.
        if first.plain == "--" || first.plain.hasPrefix("--") || isSymbol(first.plain) || part.contains(where: { $0.plain == "colon" || $0.plain == ".." }) { return true }
        let signs = part.dropFirst().filter { isSymbol($0.plain) }.map(\.plain)
        let names = part.filter { !isSymbol($0.plain) }
        let last = names.last!.plain
        if signs.first == "slash", first.plain == "and", last == "or" { return true }
        // "Marek's point" belongs to a sentence.
        if names.contains(where: { $0.core.contains("'") || $0.core.contains("\u{2019}") }) { return false }

        let before = (1...3).map { word(words, range.lowerBound - $0, from: range.lowerBound) }
        let after = part.last!.tail.isEmpty ? word(words, range.upperBound, from: range.upperBound - 1) : ""
        let hasCue = nameCues.contains(before[0]) || nameCues.contains(after)
        let isDescribed = articles.contains(before[0]) || articles.contains(before[1])
        func hasDigit(_ word: Word) -> Bool { word.core.contains(where: \.isNumber) || digitNames[word.plain] != nil }
        func isCapitals(_ word: Word) -> Bool { word.core.count > 1 && word.core.contains(where: \.isLetter) && word.core == word.core.uppercased() }
        // "customerId", "user_id", "src/app", "v1.2". Not "OpenAI" or "Node.js": those are names people talk about.
        func isShaped(_ word: Word) -> Bool {
            word.isFixed || word.core.contains { "_/@".contains($0) } && word.core.count > 2 || word.core.contains(where: \.isNumber) && word.core.contains(where: \.isLetter)
                || word.core.first?.isLowercase == true && word.core.contains(where: \.isUppercase)
        }
        func isDomain(_ word: Word) -> Bool { word.core.contains(".") && tops.contains(word.plain.split(separator: ".").last.map(String.init) ?? "") }

        // The ending of a file or an address, said or already written.
        var dots = 0
        for (index, one) in part.enumerated().dropFirst() where !isSymbol(one.plain) && part[index - 1].plain == "dot" {
            dots += 1
            let ending = one.plain.split(separator: ".").last.map(String.init) ?? one.plain
            guard hasEnding(ending) else { continue }
            if !plainEndings.contains(respelled[ending] ?? ending) { return true }
            if dots > 1 && index == part.count - 1 && addressEndings.contains(ending) || signs.contains("slash") || signs.contains("underscore") || hasCue || isShaped(part[index - 2]) { return true }
            // "Example dot net", but not "the notification dot app" or "the Slack dot goes".
            if addressEndings.contains(ending), !isDescribed, !English.isPlain(part[index - 2].core) || part[index - 2].plain == "example" { return true }
            if ["at", "on", "from", "see"].contains(before[0]), addressEndings.contains(ending) { return true }
        }
        // "One point oh" is no name, "v2 dot zero" is a version.
        if signs.allSatisfy({ $0 == "dot" }), names.allSatisfy(hasDigit) { return names.contains { $0.core.contains(where: \.isNumber) } || signs.count > 1 }

        // What can be the subject of "slash" and "underscore" makes them verbs.
        let isSubject = modals.contains(first.plain) || small.contains(first.plain) || first.plain.hasSuffix("ly")
            || first.plain.hasSuffix("s") && first.plain.count > 3 && !(signs.contains("slash") && folders.contains(first.plain)) && !isShaped(first)
        let isVerb = isSubject || before.contains(where: helpers.contains) && !isDomain(first)
        let slashes = signs.filter { $0 == "slash" }.count
        if first.isFixed { return true }
        if signs.contains("underscore"), signs.count > 1, !isSubject { return true }
        if names.contains(where: { $0.core.contains(".") && hasEnding($0.core) }), slashes + signs.filter({ $0 == "underscore" }).count > 0, !isVerb { return true }
        let isPath = folders.contains(first.plain) || isShaped(first) && !isDomain(first)
        guard place == .code else {
            // In prose a name without an ending needs more: "docs slash guides slash start".
            return slashes > 1 && isPath && !isVerb
        }
        let isListed = signs.allSatisfy { ["dash", "hyphen"].contains($0) }
        // Nobody slashes twice in one breath, so a plural is a folder here.
        if slashes > 1 { return !isSubject || first.plain.hasSuffix("s") && !modals.contains(first.plain) && !small.contains(first.plain) }
        if slashes == 1 {
            guard !isVerb else { return false }
            if signs.count > 1 { return isPath || hasCue || names.contains { isShaped($0) || hasDigit($0) } }
            return isPath || hasCue || hasDigit(first) && hasDigit(names[1]) || isCapitals(first) && isCapitals(names[1])
        }
        if signs.first == "underscore" {
            guard !isVerb, !small.contains(last) || last == "at" && first.plain.hasSuffix("ed") else { return false }
            return hasCue || pieces.contains(last) || isShaped(first) || isShaped(names[1]) || last == "at"
        }
        if isListed {
            // A sentence goes on behind a dash. A code does not: "USPS dash PM", "clm dash 42a", "tx dash 4098".
            guard !sentenceWords.contains(after), !isSubject || isCapitals(first) else { return false }
            if naming.contains(before[0]), first.core == first.core.lowercased() { return true }
            let isCode = isCapitals(first) || first.core.count <= 4 && first.core == first.core.lowercased() && !English.isPlain(first.core) || hasDigit(first) && first.core.contains(where: \.isLetter)
            return isCode && names.dropFirst().allSatisfy { hasDigit($0) || isCapitals($0) }
        }
        // "user dot profile dot name", "object dot method".
        return names.contains(where: isShaped) || nameCues.contains(before[0])
    }

    /// The speech model put a comma before "underscore".
    private static func isPlainJoin(_ words: [Word], _ index: Int) -> Bool { index < words.count && words[index].plain == "underscore" }

    private static func finish(_ start: Int, _ index: Int, _ used: Int, _ strong: Bool, _ words: [Word], _ place: Place) -> Int? {
        guard used > 0, strong, index > start else { return nil }
        return index - start + 1
    }

    private static func write(_ part: [Word], _ place: Place) -> String {
        var text = ""
        var index = 0
        while index < part.count {
            let word = part[index].plain
            // In the middle these are symbols; at the start or end they are names.
            if index + 1 < part.count, let symbol = symbols[word] {
                text += symbol
            } else {
                var name = part[index].core
                if text.hasSuffix(".") || text.isEmpty == false, let right = respelled[word.split(separator: ".").last.map(String.init) ?? ""],
                    text.hasSuffix(".") || name.contains(".") {
                    name = name.split(separator: ".").dropLast().map { $0 + "." }.joined() + right
                }
                let piece = word.split(separator: ".").first.map(String.init) ?? ""
                // "Two dot one" is "2.1", but "oh slash" is no zero.
                let isInside = text.last.map { "_-./".contains($0) } == true
                let isFirst = text.isEmpty && piece != "oh" && index + 2 < part.count && digitNames[part[index + 2].plain] != nil
                if let digit = digitNames[piece], isInside || isFirst {
                    name = digit + name.dropFirst(piece.count)
                } else if lowered.contains(word), !part[index].isFixed {
                    name = word
                }
                text += name
            }
            index += 1
        }
        // The host of an address is lower case.
        if let end = text.range(of: "://").map({ text[$0.upperBound...].firstIndex(of: "/") ?? text.endIndex }) {
            // In its path, "North Star" and "SCIM" are only how the model writes names; "TL-1629" is a code.
            let path = text[end...].split(separator: "/", omittingEmptySubsequences: false).map { part -> String in
                let isName = part.allSatisfy { $0.isLetter || $0 == "-" } || part.first?.isUppercase == true && part.dropFirst().first?.isLowercase == true
                return isName ? part.lowercased() : String(part)
            }
            text = text[..<end].lowercased() + path.joined(separator: "/")
        }
        return text
    }

    // MARK: Cases

    private static let caseNouns: Set<String> = [
        "name", "names", "naming", "text", "title", "titles", "key", "keys", "variable", "variables", "file", "files", "column", "columns", "style", "convention",
        "conventions", "please", "everywhere", "instead", "for", "in", "and", "or", "not", "is", "was", "does", "format", "formatting", "identifiers", "identifier",
    ]

    /// Whether a name is about to be given at `index`: "call it", "the method", "the override is".
    private static func isNaming(_ words: [Word], _ index: Int) -> Bool {
        let before = (1...4).map { word(words, index - $0, from: index) }
        let things = nameCues.union(["name", "override", "hook", "event", "type", "handler", "prop", "property", "constant", "identifier", "setting", "interface", "struct", "enum"])
        if ["call", "called", "named", "name", "rename", "define", "defines", "declare", "builds", "import", "open"].contains(before[0]) || things.contains(before[0]) { return true }
        if ["it", "that", "this"].contains(before[0]) { return ["call", "name", "rename"].contains(before[1]) }
        if before[0] == "is" { return things.contains(before[1]) }
        return before[0] == "to" && before.contains("rename")
    }

    /// "camel case user invite flow". Where the name ends is a guess, so it stops
    /// at the first small word, mark or symbol and after three words.
    private static func cases(_ words: inout [Word], _ kept: inout [String]) {
        var index = 0
        while index + 2 < words.count {
            let style = words[index].plain
            guard ["camel", "caml", "pascal", "snake", "kebab"].contains(style), ["case", "k's", "case,"].contains(words[index + 1].plain),
                // "The API returns snake case payloads" talks about the style. A name is given: "call it camel case user flow".
                isNaming(words, index),
                !caseNouns.contains(words[index + 2].plain), words[index + 1].tail.isEmpty || words[index + 1].tail == ","
            else {
                index += 1
                continue
            }
            var end = index + 2
            while end < words.count, end < index + 5, !small.contains(words[end].plain), words[end].core.allSatisfy({ $0.isLetter || $0.isNumber }) {
                end += 1
                if !words[end - 1].tail.isEmpty { break }
            }
            let parts = words[index + 2..<end].map(\.plain)
            // "Camel case field names" is many names, and none of them.
            guard parts.count >= 2, !parts.contains(where: caseNouns.contains), !(parts.last!.hasSuffix("s") && !parts.last!.hasSuffix("ss") && English.isPlain(parts.last!)) else { index += 1; continue }
            let name: String
            switch style {
            case "snake": name = parts.joined(separator: "_")
            case "kebab": name = parts.joined(separator: "-")
            default:
                let capitals = parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
                name = style == "pascal" ? capitals : capitals.prefix(1).lowercased() + capitals.dropFirst()
            }
            var whole = Word("")
            whole.core = name
            whole.tail = words[end - 1].tail
            words.replaceSubrange(index..<end, with: [whole])
            kept.append(name)
            index += 1
        }
    }

    // MARK: Line breaks and marks

    /// In front of a mark's name, these make it a thing that is talked about:
    /// "the trailing comma", "add a new line", "a trial period".
    private static let describing: Set<String> = articles.union([
        "add", "adds", "added", "insert", "remove", "removes", "removed", "delete", "deleted", "strip", "trim", "put", "type", "press", "hit", "use", "uses",
        "using", "need", "needs", "want", "missing", "trailing", "leading", "extra", "oxford", "serial", "single", "double", "final", "last", "first", "second",
        "third", "stray", "unnecessary", "decimal", "new", "blank", "empty", "next", "same", "whole", "entire", "brand", "complete", "called", "word", "say", "says",
        "said", "saying", "is", "was", "are", "with", "without", "of", "in", "per", "by", "for", "as", "like", "to", "at", "on", "from", "and", "or", "not", "only",
        "best", "great", "big", "nice", "good", "different", "separate", "similar", "exciting", "popular", "latest", "long", "short", "trial", "grace", "billing",
        "notice", "free", "time", "waiting", "week", "month", "year", "day", "current", "certain", "two", "three", "four", "five", "six", "many", "few", "more",
        "after", "before", "between", "than", "then", "both", "such", "product", "production", "clothing", "own", "why", "where", "how",
    ])
    /// Behind it, the same.
    private static let described: Set<String> = [
        "of", "item", "items", "for", "that", "in", "is", "was", "at", "to", "from", "character", "characters", "account", "accounts", "break", "breaks", "between",
        "before", "after", "per", "count", "symbol", "symbols", "sign", "key", "icon", "button", "operator", "separated", "delimited", "splice", "or", "are", "were",
        "instead", "should", "has", "does", "isn't", "means", "goes", "here", "there", "problem", "matters", "over", "into", "ends", "ended", "starts", "started",
        "feels", "looks", "breaks", "will", "would", "can", "delimiter", "terminated",
    ]

    /// Which spoken mark stands at `index`, and how many words it takes.
    private static func mark(_ words: [Word], _ index: Int) -> (text: String, length: Int, opens: Bool)? {
        let next = words[index].tail.isEmpty ? word(words, index + 1, from: index) : ""
        switch (words[index].plain, next) {
        case ("question", "mark"): return ("?", 2, false)
        case ("exclamation", "mark"), ("exclamation", "point"): return ("!", 2, false)
        case ("full", "stop"): return (".", 2, false)
        case ("open", "paren"), ("open", "parenthesis"), ("left", "paren"): return ("(", 2, true)
        case ("close", "paren"), ("close", "parenthesis"), ("closed", "paren"), ("closed", "parenthesis"), ("right", "paren"): return (")", 2, false)
        case ("open", "quote"): return ("\"", 2, true)
        case ("close", "quote"), ("end", "quote"): return ("\"", 2, false)
        case ("semicolon", _): return (";", 1, false)
        case ("comma", _): return (",", 1, false)
        case ("period", _): return (".", 1, false)
        default: return nil
        }
    }

    /// Words a question begins with.
    private static let asks: Set<String> = [
        "what", "what's", "who", "who's", "where", "where's", "when", "why", "how", "how's", "which", "whose", "is", "are", "was", "were", "do", "does", "did", "can",
        "could", "will", "would", "should", "shall", "may", "have", "has", "had", "am", "isn't", "aren't", "don't", "doesn't", "didn't", "can't", "won't", "wouldn't",
        "couldn't", "shouldn't", "haven't", "hasn't", "any", "anyone", "anybody", "right", "ready", "ok", "okay", "really", "seriously",
    ]
    /// Words a dictated letter or thought opens with.
    private static let opens: Set<String> = [
        "hi", "hello", "hey", "dear", "thanks", "thank", "yes", "yeah", "no", "ok", "okay", "well", "so", "first", "also", "however", "congratulations", "congrats",
        "great", "wow", "sorry", "cheers", "regards", "best", "sincerely", "happy", "welcome", "actually", "finally", "oh",
    ]

    /// Whether the word at `index` is the thing the sentence talks about: an article
    /// or the like stands up to three words before it, with nothing in between.
    private static func isThing(_ words: [Word], _ index: Int, starts: Set<Int>, reach: Int = 3) -> Bool {
        for back in 1...reach where index - back >= 0 {
            let one = word(words, index - back, from: index)
            if one.isEmpty || starts.contains(index - back + 1) { return false }
            guard articles.contains(one), !["which", "what"].contains(one) else { continue }
            // "Is this ready question mark": "this" is all there is.
            let isAlone = ["this", "that", "these", "those"].contains(one) && back > 1 && asks.contains(word(words, index - back - 1, from: index))
            return !isAlone
        }
        return false
    }

    private static func marks(_ words: inout [Word]) {
        // Where a spoken mark ends, a new thought begins.
        var starts: Set<Int> = [0]
        for index in words.indices {
            if let mark = mark(words, index) { starts.insert(index + mark.length) }
            if words[index].plain == "new", index + 1 < words.count, ["line", "paragraph"].contains(words[index + 1].plain) { starts.insert(index + 2) }
            if words[index].ends { starts.insert(index + 1) }
        }
        func start(_ index: Int) -> Int { starts.filter { $0 <= index && $0 < words.count }.max() ?? 0 }
        func isBreak(_ index: Int) -> Bool { index + 1 < words.count && words[index].plain == "new" && ["line", "paragraph"].contains(words[index + 1].plain) }

        func isCommand(_ index: Int, _ length: Int) -> Bool {
            let end = index + length
            let before = word(words, index - 1, from: index)
            let after = words[end - 1].tail.isEmpty ? word(words, end, from: end - 1) : ""
            // "Hi Sam comma can we meet": the greeting settles it.
            let isGreeting = words[index].plain == "comma" && opens.contains(words[start(index)].plain) && index - start(index) <= 3 && asks.contains(after)
            guard !describing.contains(before), !before.contains(where: \.isNumber), isGreeting || !described.contains(after) else { return false }
            guard isThing(words, index, starts: starts) else { return true }
            // "Thanks for the update new paragraph I will send it": a break may follow a thing, when a new sentence follows it.
            guard isBreak(index), words[end - 1].tail.isEmpty, end < words.count else { return false }
            let second = word(words, end + 1, from: end)
            return ["then", "please", "thanks", "best", "regards", "next", "finally", "also", "second", "let's"].contains(after)
                || ["i'll", "i'm", "i'd", "we'll", "we're", "you'll"].contains(after)
                || ["i", "we", "you", "they", "it"].contains(after) && ["will", "would", "am", "are", "is"].contains(second)
        }
        /// Whether the mark can stand there at all, whatever it is about.
        func fits(_ index: Int, _ text: String, _ length: Int) -> Bool {
            let end = index + length
            let isLast = end >= words.count || words[end - 1].ends
            let from = start(index)
            let first = from < words.count ? words[from].plain : ""
            switch text {
            case "?":
                // "It chokes on the unescaped question mark" is no question.
                guard index > from else { return false }
                let isLedIn = ["and", "so", "but", "or", "then"].contains(first) || opens.contains(first)
                let opening = isLedIn ? words[from..<index].dropFirst().prefix(3).map(\.plain) : []
                guard asks.contains(first) || opening.contains(where: asks.contains) else { return false }
                let next = isLast ? "" : word(words, end, from: end - 1)
                return isLast || starts.contains(end + 1) || opens.contains(next) || asks.contains(next) || ["i", "we", "you", "they", "he", "she", "it", "the", "if", "i'm", "please", "let", "let's"].contains(next)
                    || isBreak(end)
            case ",", ";":
                // Nothing ends with a comma, except the first line of a letter.
                return !isLast || end < words.count && isBreak(end)
            default: return true
            }
        }
        // Marks that come in pairs count only in pairs, and "period" only next to other
        // spoken marks: "I said no. Period." and "after the trial period" are speech.
        var pairs = Set<Int>()
        var open: Int?
        var clear = Set<Int>()
        for index in words.indices {
            guard let mark = mark(words, index), index + mark.length <= words.count else { continue }
            if mark.opens, index + mark.length < words.count {
                open = index
            } else if "\")".contains(mark.text), let from = open {
                // "The open quote needs a close quote" is about the two.
                let isSaid = from > 0 && !isThing(words, from, starts: [], reach: 2) || from == 0 && !isThing(words, index, starts: [], reach: 2)
                if isSaid, index > from + 2, !isThing(words, index, starts: [], reach: 1), !describing.contains(word(words, index - 1, from: index)) || !isThing(words, index, starts: [], reach: 2) {
                    pairs.formUnion([from, index])
                }
                open = nil
            } else if ![".", "!"].contains(mark.text), !mark.opens, isCommand(index, mark.length), fits(index, mark.text, mark.length) {
                clear.insert(index)
            }
        }
        for index in words.indices where isBreak(index) && isCommand(index, 2) { clear.insert(index) }
        // Who dictates one mark dictates others. A single comma has to follow an
        // opening ("Hi Sam comma"), or it may be the thing in a sentence that left out its article.
        let isOnlyComma = clear.count == 1 && clear.allSatisfy { words[$0].plain == "comma" || words[$0].plain == "semicolon" }
        if isOnlyComma, let only = clear.first, !opens.contains(words[start(only)].plain) || only - start(only) > 4 { clear = [] }
        // "Period", "full stop" and "exclamation mark" are also said for emphasis, and count next to others.
        var isLoud = Set<Int>()
        for index in words.indices {
            guard let mark = mark(words, index), index > 0, [".", "!"].contains(mark.text), isCommand(index, mark.length) else { continue }
            let end = index + mark.length
            guard end >= words.count || words[end - 1].ends || words[index].plain != "period" || words[end - 1].tail.isEmpty else { continue }
            if !clear.isEmpty || mark.text == "!" && opens.contains(words[start(index)].plain) && index - start(index) <= 5 { isLoud.insert(index) }
        }
        clear.formUnion(isLoud)

        var index = 0
        var removed = 0
        while index < words.count {
            if words[index].plain == "new", words[index].tail.isEmpty, index + 1 < words.count, ["line", "paragraph"].contains(words[index + 1].plain), clear.contains(index + removed) {
                var stop = Word("")
                stop.breaks = words[index + 1].plain == "line" ? 1 : 2
                words.replaceSubrange(index..<index + 2, with: [stop])
                removed += 1
                index += 1
                continue
            }
            guard let mark = mark(words, index), index + mark.length <= words.count else { index += 1; continue }
            var isMeant = "()\"".contains(mark.text) ? pairs.contains(index + removed) : clear.contains(index + removed)
            if ",.".contains(mark.text), words[index].tail.contains("?") { isMeant = false }
            guard isMeant, mark.opens ? index + mark.length < words.count : index > 0, index == 0 || words[index - 1].breaks == 0 || mark.opens else {
                index += 1
                continue
            }
            if mark.opens {
                words[index + mark.length].lead = mark.text + words[index + mark.length].lead
            } else {
                // The spoken mark takes the place of the one the model put there by itself.
                var tail = words[index - 1].tail.filter { !".,;:!?".contains($0) }
                tail += mark.text
                if ")\"".contains(mark.text) { tail += words[index + mark.length - 1].tail }
                words[index - 1].tail = tail
                words[index - 1].isMarked = true
            }
            words.removeSubrange(index..<index + mark.length)
            removed += mark.length
            if ".!?".contains(mark.text), !mark.opens, index < words.count, words[index].breaks == 0, let first = words[index].core.first, first.isLowercase {
                words[index].core = first.uppercased() + words[index].core.dropFirst()
            }
        }
        // A break starts a sentence.
        for index in words.indices.dropFirst() where words[index - 1].breaks > 0 {
            if let first = words[index].core.first, first.isLowercase { words[index].core = first.uppercased() + words[index].core.dropFirst() }
        }
    }
}
