import Foundation

/// A phrase that stands for a stored text. Rules only, no model: what is
/// pasted is exactly what was stored.
enum Snippets {
    static let longestPhrase = 60
    static let longestText = 4_000

    /// Filled in when the snippet is used.
    enum Field: String, CaseIterable {
        case date, clipboard
        var mark: String { "{\(rawValue)}" }
        var title: String { self == .date ? "Today\u{2019}s Date" : "Clipboard" }
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The snippet when the whole dictation is its phrase, or "insert" and its phrase.
    static func whole(_ text: String, _ snippets: [Snippet]) -> Snippet? {
        let said = words(text)
        guard !said.isEmpty else { return nil }
        return snippets.first { snippet in
            let phrase = words(snippet.phrase)
            return !phrase.isEmpty && !snippet.text.isEmpty && (said == phrase || said == ["insert"] + phrase)
        }
    }

    /// Where "insert" and a phrase stand inside a text. The longest phrase wins.
    private static func places(_ text: String, _ snippets: [Snippet]) -> [(range: Range<String.Index>, snippet: Snippet)] {
        var found: [(range: Range<String.Index>, snippet: Snippet)] = []
        for snippet in snippets.sorted(by: { words($0.phrase).count > words($1.phrase).count }) where !snippet.text.isEmpty {
            let parts = snippet.phrase.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "\u{2019}" }.map { word in
                NSRegularExpression.escapedPattern(for: String(word)).replacingOccurrences(of: "\u{2019}", with: "'")
                    .replacingOccurrences(of: "'", with: "['\u{2019}]?")
            }
            guard !parts.isEmpty else { continue }
            let gap = "[^\\p{L}\\p{N}]{1,3}"
            let pattern = "(?<![\\p{L}\\p{N}])insert" + gap + "[\"\u{201C}]?" + parts.joined(separator: gap) + "[\"\u{201D}]?(?![\\p{L}\\p{N}])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text), !found.contains(where: { $0.range.overlaps(range) }), isMeant(range, in: text) else { continue }
                found.append((range, snippet))
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Whoever talks about inserting, or takes it back in the same breath, does
    /// not want the text. In doubt the words stay: a stored address in the
    /// wrong chat is worse than a phrase that was not filled in.
    private static func isMeant(_ range: Range<String.Index>, in text: String) -> Bool {
        let before = text[..<range.lowerBound].split(omittingEmptySubsequences: false) { ".!?\n".contains($0) }.last.map { words(String($0)) } ?? []
        if let last = before.last {
            if notMeant.contains(last) { return false }
            // "how to insert", "I want to insert". But "send it to insert my address".
            if last == "to", let verb = before.dropLast().last, talksAbout.contains(verb) { return false }
        }
        // In the same breath, up to the end of the sentence.
        let rest = text[range.upperBound...]
        let end = rest.firstIndex { ".!?\n".contains($0) } ?? rest.endIndex
        let breath = words(String(rest[..<end]))
        if takesBack.contains(where: { breath.starts(with: $0) }) { return false }
        // The next sentence only when it is nothing but a No: "No need to call
        // first" and "Actually, after five" go on with the message.
        guard breath.isEmpty, end < rest.endIndex else { return true }
        let next = rest[rest.index(after: end)...].drop { $0.isWhitespace }
        return !isNo(next)
    }

    /// "No.", "Wait, no.", "Never mind.", "No, the office."
    private static func isNo(_ text: Substring) -> Bool {
        let sentence = text.prefix { !".!?\n".contains($0) }
        let said = words(String(sentence))
        guard let first = said.first else { return false }
        if [["never", "mind"], ["nevermind"], ["forget", "it"], ["forget", "that"], ["scratch", "that"]].contains(said) { return true }
        // A No of its own, also after one word: "Actually, no".
        let parts = sentence.split(separator: ",").map { words(String($0)) }
        if parts.prefix(2).contains(["no"]) || parts.prefix(2).contains(["nope"]) { return true }
        return first == "wait" && parts[0].count == 1
    }

    private static let notMeant: Set<String> = [
        "i", "you", "we", "they", "he", "she", "it", "who", "people", "me", "us", "them", "not", "never", "dont", "doesnt", "didnt", "cant", "cannot", "wont",
        "wouldnt", "shouldnt", "couldnt", "can", "could", "should", "would", "will", "shall", "must", "may", "might", "did", "does", "do", "always",
        "say", "says", "said", "saying", "ill", "youll", "itll", "theyll", "without", "phrase", "command", "word", "words",
    ]
    private static let talksAbout: Set<String> = [
        "how", "want", "wants", "wanted", "need", "needs", "needed", "try", "tries", "tried", "trying", "going", "able", "where", "when", "whether", "like",
        "have", "has", "had", "used", "forgot", "forget", "remember", "supposed", "allowed", "not", "what", "told", "tell", "asked", "ask", "me", "you", "him",
        "her", "them", "us", "sotto", "refuses", "refused", "fails", "failed", "way", "possible", "easy", "hard",
    ]
    private static let takesBack: [[String]] = [
        ["no"], ["nope"], ["wait"], ["scratch"], ["never", "mind"], ["nevermind"], ["sorry"], ["i", "mean"], ["actually"], ["or", "rather"], ["rather"],
        ["not", "that"], ["forget"], ["strike"], ["delete"], ["undo"], ["cancel"], ["leave", "it"], ["leave", "that"], ["hold", "on"], ["oops"],
    ]

    static func inside(_ text: String, _ snippets: [Snippet]) -> [Snippet] { places(text, snippets).map(\.snippet) }

    /// Puts the texts in. The clipboard stays as its mark: see `fill`.
    static func expand(_ text: String, _ snippets: [Snippet], now: Date = Date()) -> String {
        var result = text
        for place in places(text, snippets).reversed() {
            var end = place.range.upperBound
            let stored = dated(place.snippet.text, now: now)
            // "insert my address." and a stored text that ends with its own mark.
            if let last = stored.last, ".!?".contains(last), end < text.endIndex, text[end] == "." { end = text.index(after: end) }
            result.replaceSubrange(place.range.lowerBound..<end, with: stored)
        }
        return result
    }

    static func dated(_ text: String, now: Date = Date()) -> String {
        text.replacingOccurrences(of: Field.date.mark, with: now.formatted(date: .long, time: .omitted))
    }

    /// Puts the clipboard in, just before the paste. History keeps the mark, so
    /// nothing that was only on the clipboard is saved.
    static func fill(_ text: String, clipboard: String?) -> String {
        text.replacingOccurrences(of: Field.clipboard.mark, with: clipboard ?? "")
    }

    /// Why a phrase is a poor choice, or nil.
    static func problem(with phrase: String, others: [Snippet], isEveryday: (String) -> Bool) -> String? {
        let own = words(phrase)
        if own.isEmpty { return "Type the phrase you will say." }
        if phrase.count > longestPhrase { return "A phrase this long is hard to say the same way twice." }
        if others.contains(where: { words($0.phrase) == own }) { return "Another snippet has this phrase." }
        if own.count <= 2, own.allSatisfy(isEveryday) {
            return "You may say this without meaning the snippet. Three words or a name are safer."
        }
        return nil
    }

    // MARK: Texts dictated again and again

    /// Nearly the same words, for texts of a dozen words or more.
    static func isNearlySame(_ one: String, _ two: String) -> Bool { isNearlySame(Bag(words(one)), Bag(words(two))) }

    /// The words of a text, and how often each is in it.
    private struct Bag {
        let words: [String]
        let counts: [String: Int]
        init(_ words: [String]) {
            self.words = words
            counts = words.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        }
    }

    private static func isNearlySame(_ one: Bag, _ two: Bag) -> Bool {
        let (a, b) = (one.words, two.words)
        guard min(a.count, b.count) >= 12, Double(min(a.count, b.count)) >= Double(max(a.count, b.count)) * 0.8 else { return false }
        // Two texts share at most the words that are in both, in any order. Most pairs end here.
        let shared = one.counts.reduce(0) { $0 + min($1.value, two.counts[$1.key] ?? 0) }
        guard Double(a.count + b.count - 2 * shared) <= Double(a.count + b.count) * 0.15 else { return false }
        let changes = b.difference(from: a)
        return Double(changes.insertions.count + changes.removals.count) <= Double(a.count + b.count) * 0.15
    }

    /// Texts that were dictated three times or more, newest wording first.
    static func repeated(_ texts: [(text: String, date: Date)]) -> [(text: String, times: Int)] {
        let long = texts.sorted { $0.date > $1.date }.lazy.map { (text: $0.text, bag: Bag(words($0.text))) }.filter { $0.bag.words.count >= 12 }.prefix(400)
        var groups: [(text: String, bag: Bag, times: Int)] = []
        for one in long {
            if Task.isCancelled { return [] }
            if let index = groups.firstIndex(where: { isNearlySame($0.bag, one.bag) }) { groups[index].times += 1 } else { groups.append((one.text, one.bag, 1)) }
        }
        return groups.filter { $0.times >= 3 }.map { ($0.text, $0.times) }
    }
}
