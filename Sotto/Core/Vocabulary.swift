import AppKit
import Foundation

/// A word or name the speaker uses that a speech model would not know:
/// projects, products, people. Stored encrypted, like the history.
struct VocabularyTerm: Identifiable, Hashable, Codable {
    enum Source: String, Codable, CaseIterable {
        case manual, wisprFlow, sotto, conversations, projects

        var title: String {
            switch self {
            case .manual: return "Added by you"
            case .wisprFlow: return "Wispr Flow"
            case .sotto: return "Sotto history"
            case .conversations: return "Claude Code"
            case .projects: return "Project folders"
            }
        }
    }

    var id = UUID().uuidString
    /// The spelling to deliver.
    var text: String
    /// Spellings the speech model produced instead. Rewritten to `text` after transcription.
    var aliases: [String] = []
    var source: Source = .manual
    var enabled = true
    var createdAt = Date()
    /// The lowercase form is not an everyday English word, so any casing of it
    /// can be rewritten to `text` without touching ordinary sentences.
    var fixCase = false

    var key: String { VocabularyText.key(text) }
}

/// Text-level dictionary logic: rewriting misheard spellings and picking the
/// terms a transcript probably mentions. Pure functions, no state.
enum VocabularyText {
    /// Lowercased letters and digits only, used to compare spellings.
    static func key(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    /// Levenshtein distance over characters.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a)
        let b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// 1 for identical keys, falling towards 0 as more characters differ.
    static func similarity(_ a: String, _ b: String) -> Double {
        let longest = max(a.count, b.count)
        guard longest > 0 else { return 1 }
        return 1 - Double(editDistance(a, b)) / Double(longest)
    }

    /// How close a heard spelling must be to a term before it counts as the
    /// same word. Short words need to be closer, because a one letter change
    /// in a four letter word is already a different word most of the time.
    static func threshold(forLength length: Int) -> Double {
        switch length {
        case ..<4: return 1
        case 4...5: return 0.7
        default: return 0.6
        }
    }

    // MARK: Rewriting

    /// Rewrites misheard spellings (aliases) to the dictionary spelling, and
    /// fixes the casing of terms that are not everyday words. Whole words only,
    /// so "Zeti" becomes "Zedi" but "Zetis" is left alone. Casing is only ever
    /// raised ("zedi" to "Zedi"); an all-lowercase term never lowers a word,
    /// which would undo the capital at the start of a sentence.
    static func apply(_ terms: [VocabularyTerm], to text: String) -> String {
        var rules: [(pattern: String, replacement: String)] = []
        for term in terms where term.enabled {
            var spellings = term.aliases
            if term.fixCase && term.text != term.text.lowercased() { spellings.append(term.text) }
            for spelling in spellings {
                if let pattern = pattern(for: spelling) { rules.append((pattern, term.text)) }
            }
        }
        // Longer spellings first, so "cloud bot" wins over a rule for "cloud".
        rules.sort { $0.pattern.count > $1.pattern.count }

        var result = text
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive]) else {
                continue
            }
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: NSRegularExpression.escapedTemplate(for: rule.replacement))
        }
        return result
    }

    /// A whole-word, case-insensitive pattern. Words of a multi-word spelling
    /// match across any run of spaces or hyphens.
    private static func pattern(for spelling: String) -> String? {
        let words = spelling.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty, key(spelling).count >= 2 else { return nil }
        return "(?<![\\p{L}\\p{N}])" + words.joined(separator: "[\\s\\-]+") + "(?![\\p{L}\\p{N}])"
    }

    // MARK: Glossary for the cleanup model

    /// The dictionary terms a transcript probably mentions, closest first.
    /// Matching is by spelling similarity, so a misheard form still counts.
    /// Only these are shown to the cleanup model, which keeps its prompt short
    /// and stops it from forcing unrelated terms into the text.
    ///
    /// `isEveryday` says whether a word is ordinary English. Ordinary words only
    /// match a term exactly, so "nice" never brings in "Nico".
    static func glossary(
        for text: String, terms: [VocabularyTerm], limit: Int = 12, isEveryday: (String) -> Bool = { _ in false }
    ) -> [String] {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { key(String($0)) }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let everyday = words.map(isEveryday)

        var scored: [(text: String, score: Double)] = []
        for term in terms where term.enabled {
            var best = 0.0
            for spelling in ([term.text] + term.aliases).map(key) where spelling.count >= 3 {
                best = max(best, bestMatch(of: spelling, in: words, everyday: everyday))
                if best == 1 { break }
            }
            if best > 0 { scored.append((term.text, best)) }
        }
        return scored.sorted { $0.score > $1.score }.prefix(limit).map(\.text)
    }

    /// Best similarity of `spelling` to any word, or to two or three words run
    /// together for longer spellings ("cloud flare" for "Cloudflare"). Returns
    /// 0 when nothing reaches the threshold for the spelling's length. Runs of
    /// everyday words (flagged in `everyday`) only count on an exact match.
    static func bestMatch(of spelling: String, in words: [String], everyday: [Bool] = []) -> Double {
        let minimum = threshold(forLength: spelling.count)
        let maxWords = spelling.count >= 6 ? 3 : 1
        var best = 0.0
        for start in words.indices {
            var joined = ""
            var allEveryday = true
            for end in start..<min(words.count, start + maxWords) {
                joined += words[end]
                allEveryday = allEveryday && (end < everyday.count && everyday[end])
                if allEveryday {
                    if joined == spelling { return 1 }
                    if joined.count > spelling.count { break }
                    continue
                }
                let longest = max(joined.count, spelling.count)
                if Double(abs(joined.count - spelling.count)) > Double(longest) * (1 - minimum) {
                    if joined.count > spelling.count { break }
                    continue
                }
                let score = similarity(joined, spelling)
                if score >= minimum { best = max(best, score) }
            }
        }
        return best
    }
}

/// "Zeti, Zeddy" as typed in the dictionary fields.
func splitAliases(_ text: String) -> [String] {
    text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
}

/// Adds spellings that are not already present (compared by letters only),
/// leaving out the word itself.
func mergeAliases(_ base: [String], _ extra: [String], excluding text: String) -> [String] {
    var result: [String] = []
    var seen: Set<String> = [VocabularyText.key(text)]
    for alias in base + extra {
        let key = VocabularyText.key(alias)
        // A spelling that differs from the word only by spacing still needs a rule
        // ("Nicolo Di Ferdinando"), so compare exact text for those.
        let identity = key == VocabularyText.key(text) ? alias.lowercased() : key
        guard !key.isEmpty, alias.lowercased() != text.lowercased(), seen.insert(identity).inserted else { continue }
        result.append(alias)
    }
    return result
}

/// Everyday-English checks backed by the system spelling dictionary. Main
/// thread only, because NSSpellChecker is not thread safe.
@MainActor
enum English {
    private static var cache: [String: Bool] = [:]

    /// True when every word of `text` is in the system's English dictionary,
    /// checked in lowercase so a brand that is only known capitalized
    /// ("Spotify") or a word macOS learned from you does not count.
    static func isEveryday(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" })
        guard !words.isEmpty else { return false }
        return words.allSatisfy { isEverydayWord(String($0)) }
    }

    static func isEverydayWord(_ word: String) -> Bool {
        if let known = cache[word] { return known }
        let known = wordList.contains(word) || isKnownSpelling(word)
        cache[word] = known
        return known
    }

    /// True when the system spell checker accepts this exact spelling.
    static func isKnownSpelling(_ word: String) -> Bool {
        let miss = NSSpellChecker.shared.checkSpelling(
            of: word, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        return miss.location == NSNotFound
    }

    /// Loads the word list off the main thread, so the first dictation does not pay for it.
    nonisolated static func warmUp() { _ = wordList.count }

    /// The Unix word lists that ship with macOS, lowercased. Unlike the spell
    /// checker they include capitalized-only words (months, places, common
    /// first names) and never learn the user's own words.
    nonisolated private static let wordList: Set<String> = {
        var words = Set<String>()
        for path in ["/usr/share/dict/words", "/usr/share/dict/propernames"] {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) { words.insert(line.lowercased()) }
        }
        return words
    }()

    /// The checker's first suggestion for a misspelled word, if any.
    static func firstGuess(for word: String) -> String? {
        let range = NSRange(location: 0, length: (word as NSString).length)
        return NSSpellChecker.shared.guesses(
            forWordRange: range, in: word, language: "en", inSpellDocumentWithTag: 0)?.first
    }
}
