import Foundation
import NaturalLanguage

/// Greetings and sign-offs, in the languages people write mail in.
enum MailWords {
    /// Longest first, so that "Dear all" is not "Dear".
    private static let greetings = [
        "good morning", "good afternoon", "good evening", "morning", "hi", "hey", "hello", "dear", "hiya",
        "guten morgen", "guten tag", "guten abend", "sehr geehrte", "sehr geehrter", "liebe", "lieber", "hallo", "moin", "servus",
        "bonjour", "bonsoir", "salut", "cher", "chère", "coucou", "hola", "buenos días", "buenas tardes", "estimado", "estimada", "querido", "querida",
        "ciao", "buongiorno", "gentile", "caro", "cara", "olá", "oi", "bom dia", "prezado", "prezada", "beste", "geachte", "goedemorgen", "dag",
        "hej", "hei", "kära", "kjære", "kære", "cześć", "dzień dobry", "witam", "ahoj", "dobrý den",
    ].sorted { $0.count > $1.count }

    private static let signOffs = [
        "thanks again", "thanks so much", "thanks a lot", "many thanks", "thanks in advance", "thanks", "thank you", "thank you very much", "cheers", "all the best", "best wishes",
        "best regards", "kind regards", "warm regards", "with kind regards", "warmly", "regards", "best", "yours sincerely", "yours faithfully", "sincerely", "take care", "talk soon", "speak soon",
        "see you soon", "love", "xoxo", "lots of love", "much appreciated", "have a good weekend", "have a great day",
        "viele grüße", "liebe grüße", "beste grüße", "herzliche grüße", "schöne grüße", "mit freundlichen grüßen", "freundliche grüße", "grüße", "gruß", "lg", "vg", "mfg", "danke",
        "vielen dank", "cordialement", "bien cordialement", "bien à vous", "merci", "à bientôt", "bises", "amicalement", "saludos", "un saludo", "un abrazo", "gracias", "atentamente", "cordiali saluti", "un saluto", "grazie",
        "a presto", "distinti saluti", "abraços", "um abraço", "obrigado", "obrigada", "atenciosamente", "groeten", "groetjes", "met vriendelijke groet", "bedankt", "mvg", "hälsningar",
        "med vänliga hälsningar", "tack", "mvh", "med vennlig hilsen", "med venlig hilsen", "hilsen", "takk", "tak", "pozdrawiam", "dziękuję", "z poważaniem",
    ].sorted { $0.count > $1.count }

    /// Who is greeted without a name.
    static let everybody: Set<String> = [
        "all", "everyone", "everybody", "team", "there", "folks", "both", "guys", "friends", "sir", "madam", "colleagues", "again", "you",
        "zusammen", "alle", "damen", "herren", "leute", "tous", "toutes", "todos", "a", "tutti", "allemaal", "alla", "ladies", "gentlemen",
    ]
    private static let joins: Set<String> = ["and", "und", "et", "y", "e", "en", "och", "og", "i", "&", "or"]
    static let titles: Set<String> = [
        "mr", "mrs", "ms", "miss", "mx", "dr", "prof", "professor", "doctor", "herr", "herrn", "frau", "monsieur", "madame", "m", "mme", "señor", "señora", "sr", "sra",
        "signor", "signora", "dott", "dhr", "mevrouw", "meneer", "pan", "pani",
    ]

    /// Greetings that are first names or everyday words elsewhere: "Cara Jones,
    /// who runs the shop" greets nobody. They count in a text of their language.
    private static let homes: [String: Set<String>] = [
        "cara": ["it", "pt"], "caro": ["it", "pt"], "gentile": ["it"], "cher": ["fr"], "dag": ["nl"], "beste": ["nl"], "oi": ["pt"],
    ]

    /// The language of a text, when that is as good as sure.
    static func language(of text: String, least: Double = 0.7) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 1).first { $0.value >= least }?.key.rawValue
    }

    struct Greeting: Equatable {
        /// "Hi"
        var word: String
        /// "Tom and Priya", or empty.
        var who: String
        /// "," or "!" or nothing.
        var mark: String
        /// Where what follows starts, and whether a line break stood in between.
        var end: String.Index
        var hasBreak: Bool

        /// What follows begins with somebody else's name, or says who the first one
        /// is: "Hi Tom, Sarah, ..." greets Sarah too, or is about her. Nobody here can tell.
        var isUnsure = false

        /// The names in it, without titles and "all".
        var names: [String] {
            who.split(whereSeparator: { " ,/&+".contains($0) }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
                .filter { $0.first?.isUppercase == true && !everybody.contains($0.lowercased()) && !titles.contains($0.lowercased()) && !joins.contains($0.lowercased()) }
        }
    }

    private static func starts(_ text: Substring, with phrase: String) -> String.Index? {
        guard let hit = text.range(of: phrase, options: [.caseInsensitive, .anchored]) else { return nil }
        guard let next = text[hit.upperBound...].first else { return hit.upperBound }
        return next.isLetter || next.isNumber || next == "'" || next == "\u{2019}" ? nil : hit.upperBound
    }

    /// "Hi Tom, ..." at the start of a text. Nil for "Hello world is a program".
    static func greeting(in text: String) -> Greeting? {
        let start = text.firstIndex { !$0.isWhitespace } ?? text.endIndex
        guard let (_, after) = greetings.lazy.compactMap({ word in starts(text[start...], with: word).map { (word, $0) } }).first else { return nil }
        if let languages = homes[text[start..<after].lowercased()], language(of: text).map(languages.contains) != true { return nil }
        var index = after
        var who = text[after..<after]
        var count = 0
        let first = index
        // Up to five words: names, titles, "and", "all".
        while index < text.endIndex, count < 5 {
            let gap = text[index...].prefix { $0 == " " }
            // "Buongiorno, Marta": the name may come behind a comma only with some; not followed here.
            let token = text[gap.endIndex...].prefix { $0.isLetter || $0.isNumber || "-'\u{2019}/&".contains($0) }
            guard !gap.isEmpty, let letter = token.first else { break }
            let low = token.lowercased()
            guard letter.isUppercase || everybody.contains(low) || joins.contains(low) && count > 0 || titles.contains(low) else { break }
            index = token.endIndex
            count += 1
            // "Ms. Novak"
            if titles.contains(low), index < text.endIndex, text[index] == "." { index = text.index(after: index) }
            who = text[first..<index]
        }
        // "Hi Tom, Priya and Lee," on a line of its own: all of them are greeted.
        // Without the line break it may as well be "Hi Tom, Priya and Lee, our
        // designers, are ill": see `isUnsure`.
        if !who.isEmpty, let more = text[index...].range(
            of: #"^(?:, *\p{Lu}[\p{L}'\x{2019}-]+)+(?:,? (?:and|und|et|y|e|en|och|og|&) \p{Lu}[\p{L}'\x{2019}-]+)?(?=[,!:.]?[ \t]*\n)"#, options: .regularExpression) {
            index = more.upperBound
            who = text[first..<index]
        }
        let mark = text[index...].prefix { ",.!:;-\u{2013}\u{2014} ".contains($0) }
        let rest = text[mark.endIndex...]
        let hasBreak = rest.first?.isNewline == true
        let sign = String(mark.trimmingCharacters(in: .whitespaces).prefix(1))
        // Without a mark or a new line it is a sentence like any other.
        guard hasBreak || !sign.isEmpty || rest.isEmpty else { return nil }
        guard hasBreak || rest.isEmpty || mark.last == " " else { return nil }
        let next = rest.firstIndex { !$0.isWhitespace } ?? text.endIndex
        let whole = who.trimmingCharacters(in: .whitespaces)
        return Greeting(
            word: String(text[start..<after]), who: whole, mark: sign, end: next, hasBreak: hasBreak,
            isUnsure: ["god", "lord", "me", "oh"].contains(whole.lowercased()) || !hasBreak && ",:".contains(sign) && isAboutSomebody(text[next...]))
    }

    private static let name = #"\p{Lu}[\p{L}'\x{2019}.-]+(?: \p{Lu}[\p{L}'\x{2019}.-]+){0,2}"#
    /// "Sarah, can you", "Kasia, our designer, will", "Priya and Lee, the report", "who runs the shop", "the song, is".
    private static let named = try! NSRegularExpression(pattern: "^\(name)(?:,? (?:and|und|et|y|e|en|och|og|or|&) \(name))?[,!:]")
    private static let explained = try! NSRegularExpression(
        pattern: #"^(?:who|whose|whom|which|(?:the|our|my|your|his|her|their|a|an) (?:\p{L}+ ){0,1}\p{L}+, (?!(?:thank|sorry|call|see|tell|ask|send|and|but|so|or|because|if|when|as|then|please|which|we|you|it|they|he|she|that|this|let|just|not|thanks)\b)\p{Ll}\p{L}*)\b"#)

    private static func isAboutSomebody(_ rest: Substring) -> Bool {
        let rest = String(rest)
        let all = NSRange(rest.startIndex..., in: rest)
        if explained.firstMatch(in: rest, range: all) != nil { return true }
        guard let hit = named.firstMatch(in: rest, range: all), let range = Range(hit.range, in: rest) else { return false }
        // "Yes, that works" and "However, we" begin a sentence. A day or a place may be a list.
        return !rest[range].split { !$0.isLetter && $0 != "'" && $0 != "\u{2019}" }.allSatisfy { English.isPlain(String($0)) }
    }

    struct SignOff: Equatable {
        /// "Best regards"
        var phrase: String
        var mark: String
        /// The name below or beside it, or empty.
        var name: String
        var isNameBelow: Bool
        /// Where the sign-off starts.
        var start: String.Index
    }

    /// The end of a text that is a sign-off: "... Thanks, Nora". `own` are the
    /// writer's names; without them only one or two capitalized words count as one.
    static func signOff(in text: String, own: Set<String> = []) -> SignOff? {
        let whole = text[..<(text.lastIndex { !$0.isWhitespace }.map(text.index(after:)) ?? text.startIndex)]
        // Only what stands behind the end of a sentence, or on a line of its own.
        var starts: [String.Index] = []
        var index = whole.endIndex
        var words = 0
        while index > whole.startIndex, words < 9 {
            index = whole.index(before: index)
            let character = whole[index]
            if character.isWhitespace { words += 1 }
            if character.isNewline || ".!?".contains(character) {
                let next = whole.index(after: index)
                // "Ask Dr. Love" does not end behind "Dr."
                let word = whole[..<index].reversed().prefix { $0.isLetter }.reversed().map { String($0) }.joined().lowercased()
                let isShort = character == "." && (word.count == 1 || titles.contains(word) || ["st", "vs", "jr", "etc", "approx"].contains(word))
                if next < whole.endIndex, character.isNewline || whole[next].isWhitespace && !isShort { starts.append(next) }
            }
        }
        if words < 9 { starts.append(whole.startIndex) }
        var best: SignOff?
        for start in starts {
            guard let first = whole[start...].firstIndex(where: { !$0.isWhitespace }) else { continue }
            guard let end = signOffs.lazy.compactMap({ self.starts(whole[first...], with: $0) }).first else { continue }
            let mark = whole[end...].prefix { ",.!-\u{2013}\u{2014} ".contains($0) }
            var name = whole[mark.endIndex...]
            let isBelow = name.first?.isNewline == true
            name = name.drop(while: \.isWhitespace)
            while let last = name.last, ".,!".contains(last), name.count > 2 { name.removeLast() }
            let parts = name.split(separator: " ")
            let isName = parts.isEmpty || !name.contains(where: \.isNewline) && parts.count <= 3 && parts.allSatisfy { $0.first?.isLetter == true && ($0.first!.isUppercase || own.contains($0.lowercased())) }
            guard isName, parts.isEmpty || own.isEmpty || parts.contains(where: { part in
                let low = part.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return own.contains(low) || low.count == 1 && own.contains { $0.hasPrefix(low) }
            }) else { continue }
            best = SignOff(
                phrase: String(whole[first..<end]), mark: String(mark.trimmingCharacters(in: .whitespaces).prefix(1)), name: String(name), isNameBelow: isBelow, start: first)
        }
        return best
    }
}

/// How the owner writes mail: only form, counted in the mail they sent. It is
/// carried out by rule after cleanup, in mail only. No rule adds, drops or
/// swaps a word, apart from the short and long forms of the same words.
struct MailHabits: Codable, Equatable, Sendable {
    struct Greeting: Codable, Hashable, Sendable {
        /// The word they use most, to show it. It is never put in place of another.
        var word: String
        var mark: String
        var ownLine: Bool
        var gap: Bool
    }
    struct SignOff: Codable, Hashable, Sendable {
        var phrase: String
        var mark: String
        var nameBelow: Bool
    }
    enum Forms: String, Codable, Sendable { case short, long }

    var greeting: Greeting?
    var signOff: SignOff?
    /// Sentences in a paragraph, for those who write short ones.
    var paragraph: Int?
    /// They also do that in a mail of two or three sentences.
    var evenShort: Bool?
    var noExclamation: Bool?
    var forms: Forms?
    var dashes: Bool?

    static let none = MailHabits()
    var isEmpty: Bool { self == .none }

    /// One thing about how they write, to take or leave.
    enum Kind: String, CaseIterable, Codable, Identifiable, Sendable {
        case greeting, signOff, paragraph, exclamation, forms, lists
        var id: String { rawValue }
    }

    var kinds: [Kind] { Kind.allCases.filter { line($0) != nil } }

    func line(_ kind: Kind) -> String? {
        switch kind {
        case .greeting:
            return greeting.map { "Greeting like \u{201C}\($0.word) Name\($0.mark)\u{201D}" + ($0.ownLine ? " on a line of its own." : " with the text right behind it.") }
        case .signOff:
            return signOff.map { "Sign-off like \u{201C}\($0.phrase)\($0.mark)\u{201D} on a line of its own" + ($0.nameBelow ? ", your name below it." : ", your name beside it.") }
        case .paragraph: return paragraph.map { $0 == 1 ? "A new paragraph for every sentence." : "Short paragraphs, about \($0) sentences each." }
        case .exclamation: return noExclamation == true ? "No exclamation marks." : nil
        case .forms: return forms.map { $0 == .short ? "Short forms such as don\u{2019}t and we\u{2019}re." : "Long forms such as do not and we are." }
        case .lists: return dashes.map { $0 ? "Lists with dashes." : "Lists with numbers." }
        }
    }

    func only(_ kinds: Set<Kind>) -> MailHabits {
        var result = self
        if !kinds.contains(.greeting) { result.greeting = nil }
        if !kinds.contains(.signOff) { result.signOff = nil }
        if !kinds.contains(.paragraph) { (result.paragraph, result.evenShort) = (nil, nil) }
        if !kinds.contains(.exclamation) { result.noExclamation = nil }
        if !kinds.contains(.forms) { result.forms = nil }
        if !kinds.contains(.lists) { result.dashes = nil }
        return result
    }

    /// These habits with what a later reading found. What was found and left goes.
    func replaced(by new: MailHabits, taking kinds: Set<Kind>) -> MailHabits {
        var result = only(Set(Kind.allCases).subtracting(new.kinds))
        let taken = new.only(kinds)
        result.greeting = taken.greeting ?? result.greeting
        result.signOff = taken.signOff ?? result.signOff
        if taken.paragraph != nil { (result.paragraph, result.evenShort) = (taken.paragraph, taken.evenShort) }
        result.noExclamation = taken.noExclamation ?? result.noExclamation
        result.forms = taken.forms ?? result.forms
        result.dashes = taken.dashes ?? result.dashes
        return result
    }

    // MARK: Carrying it out

    /// `isInside` says that the text goes into a line that has text already:
    /// then nothing gets lines of its own.
    func apply(to text: String, own: Set<String> = [], isInside: Bool = false) -> String {
        guard !isEmpty, text.contains(where: \.isLetter) else { return text }
        var body = text
        if let forms { body = forms == .long ? MailForms.long(body) : MailForms.short(body) }
        if noExclamation == true { body = Self.withoutExclamation(body) }
        if dashes == true { body = Self.dashed(body) }
        guard !isInside else { return body }

        var head = "", tail = ""
        if let greeting, let found = MailWords.greeting(in: body), !found.isUnsure, !found.who.isEmpty, found.end < body.endIndex {
            let rest = String(body[found.end...])
            head = found.word + " " + found.who + greeting.mark + (greeting.ownLine ? greeting.gap ? "\n\n" : "\n" : " ")
            // "iPhone" and "index.ts" have the letters they have.
            let next = rest.prefix { !$0.isWhitespace }
            let isFixed = next.dropFirst().contains { $0.isUppercase || $0.isNumber || "./@_".contains($0) } && next.first?.isLowercase == true && !next.dropFirst().dropLast().allSatisfy(\.isLowercase)
            body = greeting.ownLine && !Self.isGerman(found.word) && !isFixed ? rest.prefix(1).uppercased() + rest.dropFirst() : rest
        }
        // "Got it. Thanks!" without a name stays as it is: nothing was counted that says where it goes.
        if let signOff, !own.isEmpty, let found = MailWords.signOff(in: body, own: own), !found.name.isEmpty, found.start > body.startIndex {
            let phrase = found.phrase.prefix(1).uppercased() + found.phrase.dropFirst()
            tail = "\n\n" + phrase + signOff.mark + (signOff.nameBelow ? "\n" : " ") + found.name
            body = String(body[..<found.start]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Counted in mails of four sentences and more, so a short answer stays in one piece.
        let sentences = body.components(separatedBy: "\n").reduce(0) { $0 + CleanupPieces.sentences($1).count }
        if let paragraph, sentences >= 4 || evenShort == true && sentences >= (head.isEmpty ? 3 : 2) {
            // A block with lines in it is a list or was set by hand.
            body = body.components(separatedBy: "\n\n").map { $0.contains(where: \.isNewline) ? $0 : Self.cut($0, paragraph) }.joined(separator: "\n\n")
        }
        return head + body + tail
    }

    /// "Hallo Tom," goes on in small letters, or with a noun. Nobody here can tell.
    private static func isGerman(_ word: String) -> Bool { ["hallo", "liebe", "lieber", "sehr geehrte", "sehr geehrter", "moin", "guten tag", "guten morgen"].contains(word.lowercased()) }

    /// Only a whole list, 1, 2 and so on: "24. Dezember" is a date. And only when nothing speaks of its numbers.
    private static func dashed(_ text: String) -> String {
        guard text.range(of: #"(?i)\b(?:steps?|numbers?|points?|items?|no\.|nr\.) ?\d"#, options: .regularExpression) == nil else { return text }
        var lines = text.components(separatedBy: "\n")
        func number(_ index: Int) -> Int? {
            guard lines.indices.contains(index), lines[index].range(of: #"^\d{1,2}[.)] \S"#, options: .regularExpression) != nil else { return nil }
            return Int(lines[index].prefix(while: \.isNumber))
        }
        var index = 0
        while index < lines.count {
            guard number(index) == 1, number(index + 1) == 2 else { index += 1; continue }
            var count = 1
            while number(index) == count {
                lines[index] = "- " + lines[index].drop(while: \.isNumber).dropFirst(2)
                index += 1
                count += 1
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func withoutExclamation(_ text: String) -> String {
        // Not in "!=" or "!important", and "?!" is a question.
        // "¡Qué bien!" needs both of its marks.
        guard !text.contains("\u{A1}") else { return text }
        return text.replacingOccurrences(of: #"\?!+"#, with: "?", options: .regularExpression)
            .replacingOccurrences(of: #"(?<!Yahoo)(?<=[\p{L}\p{N}\)"'\x{201D}\x{2019}])!+(?=["'\x{201D}\x{2019}\)]*(?:\s*$|\s*\n|\s+["'\x{201C}\(]?[\p{Lu}\p{N}]))"#, with: ".", options: .regularExpression)
    }

    /// Words a paragraph does not start with: they hang on the sentence before.
    private static let hanging: Set<String> = ["and", "but", "so", "or", "it", "it's", "that", "that's", "this", "they", "they're", "he", "she", "he's", "she's", "because", "then", "otherwise", "which", "these", "those", "still", "though", "however", "if"]

    private static func cut(_ body: String, _ size: Int) -> String {
        let sentences = CleanupPieces.sentences(body)
        // One sentence too many is no reason for a new paragraph.
        guard sentences.count >= size + 2 || size == 1 && sentences.count == 2 else { return body }
        var result: [String] = []
        var current: [String] = []
        for (index, sentence) in sentences.enumerated() {
            let first = sentence.split(whereSeparator: \.isWhitespace).first?.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .punctuationCharacters) ?? ""
            let isLast = index == sentences.count - 1
            // "First, sandpaper. Second, a brush." is one thing.
            if current.count >= size, !hanging.contains(first), !CleanupGuard.isCounted(sentence), !(isLast && size > 1 && current.count == size) {
                result.append(current.joined())
                current = []
            }
            current.append(sentence)
        }
        result.append(current.joined())
        return result.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n\n")
    }
}

/// "don't" and "do not". Only pairs that always mean the same.
enum MailForms {
    static let pairs: [(short: String, long: String)] = [
        ("don't", "do not"), ("doesn't", "does not"), ("didn't", "did not"), ("isn't", "is not"), ("aren't", "are not"), ("wasn't", "was not"), ("weren't", "were not"),
        ("can't", "cannot"), ("couldn't", "could not"), ("won't", "will not"), ("wouldn't", "would not"), ("shouldn't", "should not"), ("haven't", "have not"), ("hasn't", "has not"),
        ("hadn't", "had not"), ("I'm", "I am"), ("we're", "we are"), ("you're", "you are"), ("they're", "they are"), ("I've", "I have"), ("we've", "we have"), ("you've", "you have"),
        ("they've", "they have"), ("I'll", "I will"), ("we'll", "we will"), ("you'll", "you will"), ("they'll", "they will"),
    ]

    private static func replaced(_ text: String, _ from: String, _ to: String) -> String {
        guard text.range(of: from, options: [.caseInsensitive, .regularExpression]) != nil,
            let pattern = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}'\x{2019}])"# + from + #"(?![\p{L}\p{N}'\x{2019}])"#, options: .caseInsensitive) else { return text }
        var text = text
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            // "DO NOT" is meant that way.
            let old = text[range]
            if old.count > 3, old == old.uppercased() { continue }
            let isCapital = old.first?.isUppercase == true
            text.replaceSubrange(range, with: isCapital ? to.prefix(1).uppercased() + to.dropFirst() : to)
        }
        return text
    }

    static func long(_ text: String) -> String {
        pairs.reduce(text) { text, pair in
            // "Isn't it?" would become "Is not it?": a question keeps its form.
            let from = NSRegularExpression.escapedPattern(for: pair.short).replacingOccurrences(of: "'", with: #"['\x{2019}]"#)
            let isNegation = pair.short.hasSuffix("n't")
            return replaced(text, from + (isNegation ? #"(?![^.!?\n]*\?)(?!\s+(?:I|you|we|they|he|she|it)\b)"# : ""), pair.long)
        }
    }

    static func short(_ text: String) -> String {
        // "Yes, I am." and "more than I have" keep their length: something has to follow.
        pairs.reduce(text) { text, pair in
            // "I have seen" is "I've seen", "I have meetings" is not "I've meetings".
            let follows = pair.long.hasSuffix(" have")
                ? #"(?=\s+(?:not\s+|already\s+|just\s+)?(?:been|seen|done|got|had|made|sent|gone|taken|given|found|written|spoken|heard|told|begun|bought|chosen|received|asked|decided|talked|tried|agreed)\b)"#
                : ["am", "are", "will"].contains { pair.long.hasSuffix(" " + $0) } ? #"(?=\s+(?!(?:and|or|but|too|also)\b)\p{L})"# : ""
            // "Tell me where you are tomorrow": only where a thought begins. Not
            // behind "and": "Sarah and I will" is about two people.
            let starts = follows.isEmpty ? "" : #"(?<=^|\n|[.!?,;:] |\bbut |\bso |\bbecause |\bif |\bthink |\bhope )"#
            let from = starts + pair.long + follows
            return replaced(text, from, pair.short.replacingOccurrences(of: "'", with: "\u{2019}"))
        }
    }

    static func count(_ text: String) -> (short: Int, long: Int) {
        let row = " " + text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").split { !$0.isLetter && $0 != "'" }.joined(separator: " ") + " "
        func times(_ words: String) -> Int { row.components(separatedBy: " " + words.lowercased() + " ").count - 1 }
        return pairs.reduce((0, 0)) { ($0.0 + times($1.short), $0.1 + times($1.long)) }
    }
}
