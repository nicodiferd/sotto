import Foundation

/// What can be decided about a dictation without a model: where it can be cut,
/// whether anything needs fixing at all, and what the speaker took back.
enum CleanupPieces {
    // MARK: Sentences

    private static let shortWords: Set<String> = ["mr", "mrs", "ms", "dr", "st", "vs", "etc", "e.g", "i.e", "prof", "approx", "inc", "ltd", "jr", "sr", "u.s", "u.k"]
    private static let zones: Set<String> = ["Pacific", "Eastern", "Central", "Mountain", "PST", "PDT", "EST", "EDT", "CST", "CDT", "MST", "MDT", "CET", "CEST", "GMT", "UTC", "BST"]

    /// The text cut behind its sentences. Joined together they are the text again.
    static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            if ".?!".contains(text[index]), next < text.endIndex, text[next].isWhitespace, isEnd(text, start, index, next) {
                var end = next
                while end < text.endIndex, text[end].isWhitespace { end = text.index(after: end) }
                result.append(String(text[start..<end]))
                (start, index) = (end, end)
                continue
            }
            index = next
        }
        if start < text.endIndex { result.append(String(text[start...])) }
        return result
    }

    /// Whether the mark at `index` ends a sentence: not behind "Dr.", "No. 5",
    /// "J. Smith" or "5 p.m. Pacific", and never when it goes on in small letters.
    private static func isEnd(_ text: String, _ start: String.Index, _ index: String.Index, _ next: String.Index) -> Bool {
        let rest = text[next...].drop(while: \.isWhitespace)
        guard let following = rest.first else { return true }
        if following.isLowercase { return false }
        guard text[index] == "." else { return true }
        let word = text[start..<index].split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        if shortWords.contains(word.lowercased()) || word.lowercased() == "no" && following.isNumber { return false }
        if word.count == 1, word.first?.isUppercase == true, word != "I" { return false }
        if ["a.m", "p.m"].contains(word.lowercased()) { return !zones.contains(String(rest.prefix { $0.isLetter })) }
        return true
    }

    /// Words a sentence starts with when it takes back the one before it.
    private static let turns: Set<String> = ["no", "wait", "sorry", "scratch", "correction", "actually", "rather", "hmm", "oops", "strike", "never", "or", "i"]

    private static func takesBack(_ sentence: String) -> Bool {
        let words = SpokenWords.read(sentence).filter { $0.kind != .filler }.prefix(2).map(\.key)
        guard let first = words.first, turns.contains(first) else { return false }
        return first != "i" || words.last == "mean"
    }

    /// Pieces of about `size` words, cut where a sentence ends and the next one
    /// does not take it back. A cut depends only on what stands before it and
    /// on the sentence right after, so a text that grows keeps its pieces.
    static func pieces(_ text: String, size: Int, first: Int? = nil) -> [String] {
        let all = sentences(text).flatMap { $0.wordCount > size * 2 ? slices($0, size: size) : [$0] }
        var result: [String] = []
        var current = "", last = ""
        for sentence in all {
            // The first piece may be shorter: it is done while the owner still talks.
            let size = result.isEmpty ? min(first ?? size, size) : size
            // A list that is counted out loud stays together, up to three pieces long.
            let isListed = CleanupGuard.isCounted(sentence) && CleanupGuard.isCounted(last) && current.wordCount < size * 3
            if current.wordCount >= size, !takesBack(sentence), !isListed {
                result.append(current)
                current = ""
            }
            current += sentence
            last = sentence
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Speech without a single full stop: cut in front of a word that joins two thoughts.
    private static func slices(_ text: String, size: Int) -> [String] {
        var result: [String] = []
        var current = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: false) {
            if current.wordCount >= size, ["and", "so", "but", "then", "because", "also"].contains(word.lowercased()) || current.wordCount >= size * 3 / 2 {
                result.append(current)
                current = ""
            }
            current += word + " "
        }
        if text.last != " ", current.last == " " { current.removeLast() }
        if !current.isEmpty { result.append(current) }
        return result
    }

    // MARK: Nothing to do

    private static let hints: Set<String> = [
        "wait", "sorry", "scratch", "correction", "actually", "rather", "mean", "oops", "like", "guess", "basically", "literally", "instead", "never",
        "line", "paragraph", "period", "comma", "colon", "quote", "slash", "dot", "dash", "gonna", "wanna", "so", "well", "ok", "right", "anyway",
    ]

    /// Short, with capital and full stop, and without any sign of a filler, a
    /// slip, a correction, a spoken number or a name to be spelled. Asking the
    /// model could only make it slower or worse.
    static func isClean(_ text: String, glossary: [String], limit: Int = 25) -> Bool {
        guard text.wordCount <= limit, let first = text.first, first.isUppercase || first.isNumber, let last = text.last, ".?!".contains(last) else { return false }
        if text.contains("...") || text.contains("\u{2026}") || text.contains("\n") || text.contains("- ") { return false }
        guard glossary.allSatisfy({ text.contains(CleanupGuard.plainTerm($0)) }) else { return false }
        let words = SpokenWords.read(text)
        for (index, word) in words.enumerated() {
            if word.kind == .filler || hints.contains(word.key) { return false }
            // "five" is written "5", "first" may start a list.
            let isNamed = index > 0 && ["the", "my", "our", "a", "this", "that"].contains(words[index - 1].key) && Int(text[word.range]) == nil && !text[word.range].contains(" ")
                && ["first", "second", "third"].contains(text[word.range].lowercased())
            if word.kind == .number, !isNamed, text[word.range].contains(where: \.isLetter), word.key != "1" || text[word.range].lowercased() != "one" { return false }
            // The same word again right after: "on the left on the right".
            if words[(index + 1)..<min(words.count, index + 7)].contains(where: { $0.key == word.key && !["the", "a", "to", "and", "you", "it", "is", "i", "we", "my", "your"].contains(word.key) }) { return false }
            if index + 1 < words.count, words[index + 1].key == word.key { return false }
        }
        if zip(words, words.dropFirst()).contains(where: { $0.key == "you" && $1.key == "know" }) { return false }
        // A sentence that starts without a capital, or a question without its mark.
        for sentence in sentences(text) {
            if sentence.first?.isLowercase == true { return false }
            if !sentence.contains("?"), CleanupGuard.soundsLikeQuestion(String(sentence.prefix { !",;:".contains($0) })) { return false }
        }
        return true
    }

    // MARK: Taken back

    /// "Scratch that" and nothing else. "Delete that" and "strike that" are
    /// orders to somebody as often, and "never mind" is ordinary English
    /// ("I can't come on Friday. Never mind. We will find another day.").
    private static let takeBack = try! NSRegularExpression(
        pattern: #"^(?:(?:um|uh|hmm|no|oh|ok|okay|actually|wait|sorry)[,.]?\s+)*scratch that\s*(?:[.!]+\s*|,(?!\s*(?:and|then|or|from|for|with|in|on)\b)\s*|$)"#,
        options: .caseInsensitive)

    /// "Scratch that", said as a sentence of its own, takes back the sentence
    /// before it, and never more than the line it stands on: a line break was
    /// dictated. Said in passing ("scratch that itch") it is words like any
    /// other. When nothing would be left, what was said stays.
    static func withoutTakenBack(_ text: String) -> String {
        var kept: [String] = []
        var didChange = false
        for sentence in sentences(text) {
            // The words may be the last on a line and still belong to this sentence.
            let whole = NSRange(sentence.startIndex..., in: sentence)
            guard let match = takeBack.firstMatch(in: sentence, range: whole), let range = Range(match.range, in: sentence),
                let before = kept.last, let last = before.last, last != "\n" else {
                kept.append(sentence)
                continue
            }
            // Only what stands behind the last line break goes.
            let line = before.lastIndex(of: "\n").map { String(before[...$0]) } ?? ""
            kept.removeLast()
            if !line.isEmpty { kept.append(line) }
            didChange = true
            var rest = String(sentence[range.upperBound...])
            // The break behind the command, unless the line that went had left one.
            if rest.isEmpty, sentence.last == "\n", !line.isEmpty { continue }
            if rest.isEmpty, sentence.contains("\n"), !kept.isEmpty { rest = String(sentence[sentence.firstIndex(of: "\n")!...]) }
            if !rest.isEmpty { kept.append(rest.prefix(1).uppercased() + rest.dropFirst()) }
        }
        let result = kept.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return didChange && result.contains(where: \.isLetter) ? result : text
    }
}
