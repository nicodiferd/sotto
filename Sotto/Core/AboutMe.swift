import Foundation

/// Something the owner does to texts again and again, seen in their
/// corrections. After the third time Sotto proposes it as a line.
enum WritingHabit: String, CaseIterable {
    case noExclamation, noFinalPeriod, noGreeting, shortForms, longForms

    static let enough = 3

    var line: String {
        switch self {
        case .noExclamation: return "No exclamation marks."
        case .noFinalPeriod: return "No period at the end of a short message."
        case .noGreeting: return "No greeting at the start."
        case .shortForms: return "Short forms such as don\u{2019}t and it\u{2019}s."
        case .longForms: return "Do not and it is, written out."
        }
    }

    /// What one correction shows. `text` is what Sotto wrote.
    static func seen(from text: String, to wanted: String) -> [WritingHabit] {
        func count(_ pattern: String, _ text: String) -> Int {
            (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))?
                .numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? 0
        }
        let (old, new) = (text.trimmingCharacters(in: .whitespacesAndNewlines), wanted.trimmingCharacters(in: .whitespacesAndNewlines))
        // Written anew says nothing about form.
        func words(_ text: String) -> Set<String> {
            let long = text.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "n't", with: " not")
                .replacingOccurrences(of: "'s", with: " is").replacingOccurrences(of: "'m", with: " am")
            return Set(Snippets.words(long))
        }
        let (a, b) = (words(old), words(new))
        guard !a.isEmpty, Double(a.intersection(b).count) >= Double(max(a.count, b.count)) * 0.6 else { return [] }
        var found: [WritingHabit] = []
        if old.contains("!"), !new.contains("!") { found.append(.noExclamation) }
        if old.hasSuffix("."), let last = new.last, last.isLetter || last.isNumber { found.append(.noFinalPeriod) }
        let greeting = #"^(?:hi|hey|hello|dear|good morning)\b"#
        if count(greeting, old) == 1, count(greeting, new) == 0 { found.append(.noGreeting) }
        let long = #"\b(?:do not|does not|is not|it is|I am|cannot|will not|that is)\b"#
        let short = #"\b(?:don['\x{2019}]t|doesn['\x{2019}]t|isn['\x{2019}]t|it['\x{2019}]s|I['\x{2019}]m|can['\x{2019}]t|won['\x{2019}]t|that['\x{2019}]s)\b"#
        if count(long, old) > count(long, new), count(short, new) > count(short, old) { found.append(.shortForms) }
        if count(short, old) > count(short, new), count(long, new) > count(long, old) { found.append(.longForms) }
        return found
    }
}

/// Two short texts about the owner that they can read and change: how they
/// write, and what they are working on. One thing per line. Cleanup only ever
/// gets the few lines that matter for a text.
struct AboutMe: Codable, Equatable {
    enum Part: String, CaseIterable, Identifiable {
        case writing, working
        var id: String { rawValue }
        var title: String { self == .writing ? "How I write" : "What I am working on" }
        var hint: String {
            self == .writing
                ? "One wish per line, for example: No exclamation marks."
                : "One thing per line, for example: Harborline is the client with the crane."
        }
    }

    var writing: String?
    var working: String?

    /// A small model follows few and short instructions. More than this is not used.
    static let mostWords = 60
    static let mostLines = 6

    func text(_ part: Part) -> String { (part == .writing ? writing : working) ?? "" }

    mutating func set(_ part: Part, _ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        if part == .writing { writing = value } else { working = value }
    }

    func lines(_ part: Part) -> [String] {
        text(part).split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t-*\u{2022}"))
        }.filter { !$0.isEmpty }
    }

    func adding(_ line: String, to part: Part) -> String {
        let now = text(part).trimmingCharacters(in: .whitespacesAndNewlines)
        return now.isEmpty ? line : now + "\n" + line
    }

    /// The lines that fit, from the top.
    func used(_ part: Part) -> [String] {
        var words = 0
        var result: [String] = []
        for line in lines(part).prefix(part == .writing ? Self.mostLines : .max) {
            words += line.wordCount
            // What I am working on is looked up line by line, so its length matters less.
            if part == .writing, words > Self.mostWords { break }
            result.append(line)
        }
        return result
    }

    /// How many lines from the end are not used, because the text is too long.
    func unused(_ part: Part) -> Int { lines(part).count - used(part).count }

    /// What cleanup is told for one text.
    struct Told: Equatable, Sendable {
        /// Lines about something it mentions.
        var facts: [String] = []
        var wishes: [String] = []

        var before: String {
            facts.isEmpty ? "" : "<about>\nWhat the speaker's names mean. Only for spelling them right. Never write any of this out.\n\(facts.joined(separator: "\n"))\n</about>\n"
        }
        /// After the transcript: a small model follows what it read last.
        var after: String {
            wishes.isEmpty ? "" : "\n<wishes>\nHow the speaker wants the form of this text. Follow each one that applies, also against the rules above. Add nothing else.\n\(wishes.joined(separator: "\n"))\n</wishes>"
        }
    }

    @MainActor
    func told(for text: String) -> Told { Told(facts: relevant(to: text, isEveryday: English.isEveryday), wishes: used(.writing)) }

    /// True when the result has a word that was only in what the model was told,
    /// and that nobody said.
    static func leaks(_ output: String, said: String, told: [String]) -> Bool {
        let (written, spoken) = (Set(Snippets.words(output)), Snippets.words(said))
        return told.contains { line in
            Snippets.words(line).contains { word in
                // A name that was misheard ("harbor line") may be put right.
                word.count >= 4 && !plain.contains(word) && written.contains(word) && VocabularyText.bestMatch(of: word, in: spoken) == 0
            }
        }
    }
    private static let plain: Set<String> = ["that", "this", "with", "from", "have", "what", "when", "then", "than", "them", "they", "will", "there", "about"]

    /// The lines about something this text mentions: they share a name or an
    /// unusual word with it. Three at most.
    func relevant(to text: String, isEveryday: (String) -> Bool) -> [String] {
        let said = Snippets.words(text)
        let everyday = said.map(isEveryday)
        return Array(used(.working).filter { line in
            Snippets.words(line).contains { $0.count >= 4 && !isEveryday($0) && VocabularyText.bestMatch(of: $0, in: said, everyday: everyday) > 0 }
        }.prefix(3))
    }
}
