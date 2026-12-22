import Foundation

/// What the user typed, read once and then used both to look words up and to
/// highlight them. Plain words may come in any order; quoted ones must follow
/// each other.
struct SearchQuery: Hashable {
    /// One word of the query and what it accepts.
    struct Part: Hashable {
        var text: String
        /// Accepts words that start with it: "budg" finds "budget".
        var prefix = false
        /// Still being typed, so a longer word is as likely as this one.
        var open = false
        /// Accepts words that contain it: "house" finds "lighthouse".
        var inside = false
        /// Close spellings found in the index, with how sure each one is.
        var near: [String: Int] = [:]
    }

    /// One way to satisfy a unit: these words, one after the other.
    struct Alternative: Hashable {
        var parts: [Part]
        /// 100 for what was typed, less for a looser reading of it.
        var weight = 100
        /// A spelling the Directory says was misheard, not what was typed.
        var near = false
    }

    /// Something every result must have.
    struct Unit: Hashable {
        var alternatives: [Alternative]
        var quoted = false
        /// What was typed, folded and without punctuation.
        var key: String
    }

    var units: [Unit] = []
    var isEmpty: Bool { units.isEmpty }

    /// More words than this add nothing and would not fit the match bits.
    static let maxUnits = 24

    static let exact = 100

    init() {}

    init(_ text: String) {
        // Split at quotation marks: every second piece is a phrase. A phrase
        // whose closing mark is not typed yet already counts as one.
        var pieces: [String] = [""]
        for character in text.prefix(400) {
            if "\"\u{201C}\u{201D}\u{201E}\u{00AB}\u{00BB}".contains(character) {
                pieces.append("")
            } else {
                pieces[pieces.count - 1].append(character)
            }
        }
        for (index, piece) in pieces.enumerated() {
            let isLast = index == pieces.count - 1
            // The last word may still be half typed.
            let open = isLast && !(piece.last?.isWhitespace ?? true)
            if index % 2 == 1 {
                addPhrase(SearchText.layout(SearchText.tokens(piece)), open: open)
            } else {
                addWords(piece, open: open)
            }
        }
        units = Array(units.prefix(Self.maxUnits))
    }

    private mutating func addPhrase(
        _ phrase: (words: [SearchText.Token], joined: [SearchText.Token], joints: [SearchText.Joint]), open: Bool
    ) {
        guard !phrase.words.isEmpty else { return }
        func alternative(_ words: [String]) -> Alternative {
            var parts = words.map { Part(text: $0) }
            if open { (parts[parts.count - 1].prefix, parts[parts.count - 1].open) = (true, true) }
            return Alternative(parts: parts)
        }
        // "don't e-mail" is also "dont e-mail", "don't email" and "dont email".
        // "C++" is only ever "C++", never the word "C",
        // while "1,000+" also finds "1,000".
        let count = phrase.words.count
        func isMarked(_ token: SearchText.Token, _ joint: SearchText.Joint) -> Bool {
            (token.text.last == "+" || token.text.last == "#") && phrase.words[joint.at].text.count <= 2
        }
        let marked = Set(zip(phrase.joined, phrase.joints).filter { $0.1.count > 0 && isMarked($0.0, $0.1) }.map(\.1.at))
        var readings: [[String]] = []
        func read(_ at: Int, _ words: [String]) {
            guard readings.count < 16 else { return }
            guard at < count else { return readings.append(words) }
            for (token, joint) in zip(phrase.joined, phrase.joints) where joint.at == at && joint.count > 0 {
                guard isMarked(token, joint) || marked.isDisjoint(with: at..<at + joint.count) else { continue }
                read(at + joint.count, words + [token.text])
            }
            if !marked.contains(at) { read(at + 1, words + [phrase.words[at].text]) }
        }
        read(0, [])
        units.append(Unit(alternatives: readings.map(alternative), quoted: true, key: phrase.words.map(\.text).joined()))
    }

    private mutating func addWords(_ text: String, open: Bool) {
        let tokens = SearchText.tokens(text)
        var start = 0
        while start < tokens.count {
            var end = start
            while end < tokens.count, tokens[end].chunk == tokens[start].chunk { end += 1 }
            let words = tokens[start..<end].filter { !$0.joined }
            let whole = tokens[start..<end].filter {
                $0.joined && $0.start == words.first?.start && $0.end >= words.last?.end ?? 0
            }
            add(words: words.map(\.text), joined: whole.map(\.text), open: open && end == tokens.count)
            start = end
        }
    }

    private mutating func add(words: [String], joined: [String], open: Bool) {
        guard let first = words.first else { return }
        func part(_ word: String, last: Bool) -> Part {
            Part(
                text: word, prefix: (last && open) || word.count >= 3 || (word.count == 2 && word.utf8.count > 2), open: last && open, inside: word.count >= 3)
        }
        var alternatives: [Alternative] = []
        let marked = joined.first { $0.hasSuffix("+") || $0.hasSuffix("#") }
        for whole in joined { alternatives.append(Alternative(parts: [part(whole, last: true)])) }
        if words.count == 1 {
            alternatives.append(Alternative(parts: [part(first, last: true)], weight: marked == nil ? 100 : 40))
        } else {
            // "3.5" is 3 then 5, never "3" and "5" somewhere in the line.
            var parts = words.map { Part(text: $0) }
            if open { (parts[parts.count - 1].prefix, parts[parts.count - 1].open) = (true, true) }
            alternatives.append(Alternative(parts: parts))
        }
        let unit = Unit(alternatives: alternatives, key: marked ?? words.joined())
        if !units.contains(unit) { units.append(unit) }
    }
}

extension SearchQuery.Part {
    /// How well a word from the text satisfies this part, 0 when it does not.
    /// `near` is true when only a close spelling does.
    @inline(__always)
    func quality(of word: UnsafeBufferPointer<UInt8>, typed: UnsafeBufferPointer<UInt8>) -> Int {
        let (n, m) = (word.count, typed.count)
        guard n >= m, m > 0 else { return 0 }
        if memcmp(word.baseAddress!, typed.baseAddress!, m) == 0 {
            if n == m { return SearchQuery.exact }
            // Endings such as "s" or "ing" are closer than a longer word.
            if prefix { return n - m <= 3 ? (open ? 80 : 70) : (open ? 65 : 40) }
            return 0
        }
        if inside, n > m, memmem(word.baseAddress!, n, typed.baseAddress!, m) != nil { return 30 }
        return 0
    }

    func matches(_ word: String) -> (quality: Int, near: Bool) {
        var (word, typed) = (word, text)
        let quality = word.withUTF8 { word in typed.withUTF8 { self.quality(of: word, typed: $0) } }
        if quality > 0 { return (quality, false) }
        if let near = near[word] { return (near, true) }
        return (0, false)
    }
}

/// What to show results for besides the words.
struct SearchFilter: Hashable {
    enum Kind: String, CaseIterable, Identifiable {
        case dictations, meetings, notes, directory
        var id: String { rawValue }

        var title: String {
            switch self {
            case .dictations: return "Dictations"
            case .meetings: return "Meetings"
            case .notes: return "Notes"
            case .directory: return "Directory"
            }
        }
    }

    /// nil looks through everything.
    var kind: Kind?
    /// Only what this person said, by the name shown for them.
    var person: String?
    /// The same for someone with several names. With `includesGuesses`, also
    /// voices that are only suspected to be theirs.
    var people: Set<String>?
    var includesGuesses = false
    var from: Date?
    /// Exclusive.
    var to: Date?
    /// Only one dictation or meeting, by its index key.
    var item: String?
    /// Only dictations, meetings with their notes, or the Directory.
    var source: SearchItem.Source?
    /// The best line of each dictation or meeting, instead of every line.
    var onePerItem = false

    var isEmpty: Bool { self == SearchFilter() }
}

extension SearchQuery {
    /// Which words of the query this text answers, by position.
    func answered(by text: String) -> Set<Int> {
        guard !text.isEmpty else { return [] }
        return Set(units.indices.filter { index in
            var one = self
            one.units = [units[index]]
            return !one.highlights(in: text).isEmpty
        })
    }
}

// MARK: Highlighting

struct SearchHighlight: Hashable {
    var range: Range<String.Index>
    /// Matched by a close spelling, not by what was typed.
    var near: Bool
}

extension SearchQuery {
    /// The words in `text` that match, in order and without overlaps.
    func highlights(in text: String) -> [SearchHighlight] {
        guard !isEmpty, !text.isEmpty else { return [] }
        let tokens = SearchText.tokens(text)
        let (words, joined, joints) = SearchText.layout(tokens)
        var spans: [(start: Int, end: Int, near: Bool)] = []
        for unit in units {
            for alternative in unit.alternatives {
                let parts = alternative.parts
                if parts.count == 1 {
                    for token in tokens {
                        let match = parts[0].matches(token.text)
                        if match.quality > 0 { spans.append((token.start, token.end, match.near || alternative.near)) }
                    }
                } else {
                    let runs = SearchText.runs(
                        parts: parts.count, words: words.count, joints: joints,
                        word: { parts[$0].matches(words[$1].text).quality },
                        joint: { parts[$0].matches(joined[$1].text).quality })
                    for run in runs {
                        spans.append((words[run.range.lowerBound].start, words[run.range.upperBound - 1].end, alternative.near))
                    }
                }
            }
        }
        // An exact match covers the same words found by a close spelling.
        spans.sort { ($0.start, $0.near ? 1 : 0, -$0.end) < ($1.start, $1.near ? 1 : 0, -$1.end) }
        var merged: [(start: Int, end: Int, near: Bool)] = []
        for span in spans {
            if let last = merged.last, span.start < last.end {
                merged[merged.count - 1].end = max(last.end, span.end)
                merged[merged.count - 1].near = last.near && span.near
            } else {
                merged.append(span)
            }
        }
        let utf8 = text.utf8
        return merged.map {
            SearchHighlight(
                range: utf8.index(utf8.startIndex, offsetBy: $0.start)..<utf8.index(utf8.startIndex, offsetBy: $0.end),
                near: $0.near)
        }
    }
}
