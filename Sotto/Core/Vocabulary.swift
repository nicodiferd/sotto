import AppKit
import Foundation

/// An entry in the Directory: a word or name the speaker uses that a speech
/// model would not know. People, companies, software and other terms.
/// Stored encrypted, like the history.
struct VocabularyTerm: Identifiable, Hashable, Codable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case term, person, company, software
        var id: String { rawValue }

        var title: String {
            switch self {
            case .term: return "Term"
            case .person: return "Person"
            case .company: return "Company"
            case .software: return "Software"
            }
        }

        var plural: String {
            switch self {
            case .term: return "Terms"
            case .person: return "People"
            case .company: return "Companies"
            case .software: return "Software"
            }
        }

        /// What the cleanup model is told the word is.
        var hint: String? {
            switch self {
            case .term: return nil
            case .person: return "a person's name"
            case .company: return "a company"
            case .software: return "software"
            }
        }
    }

    enum Source: String, Codable, CaseIterable {
        case manual, wisprFlow, sotto, conversations, projects, corrections, survey, meetings

        var title: String {
            switch self {
            case .manual: return "Added by you"
            case .wisprFlow: return "Wispr Flow"
            case .sotto: return "Sotto history"
            case .conversations: return "Claude Code"
            case .projects: return "Project folders"
            case .corrections: return "Your corrections"
            case .survey: return "This Mac"
            case .meetings: return "Meetings"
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
    var kind: Kind = .term
    /// Who or what this is, in the user's words ("my brother", "data pipelines at work").
    var note = ""
    /// The software whose vocabulary this word belongs to, when it came from a word pack.
    var pack = ""
    /// For a person: one averaged voice print, as saved up to 0.2. Only read,
    /// through `voiceProfile`, so what was learned then still counts.
    var voice: [Float]?
    /// How many meetings that print was learned from.
    var voiceCount: Int?
    /// For a person: what their voice sounds like, learned from meetings
    /// where one of the voices was given this name. Numbers only, no audio.
    var profile: VoiceProfile?
    /// For a person: what they were called before. Meetings may still say so.
    var formerNames: [String]?

    var key: String { VocabularyText.key(text) }
}

extension VocabularyTerm {
    /// Terms saved before a field existed still load: anything missing takes its default.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(text: try values.decode(String.self, forKey: .text))
        id = try values.decodeIfPresent(String.self, forKey: .id) ?? id
        aliases = try values.decodeIfPresent([String].self, forKey: .aliases) ?? []
        source = (try? values.decodeIfPresent(Source.self, forKey: .source)) ?? .manual
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        createdAt = try values.decodeIfPresent(Date.self, forKey: .createdAt) ?? createdAt
        fixCase = try values.decodeIfPresent(Bool.self, forKey: .fixCase) ?? false
        kind = (try? values.decodeIfPresent(Kind.self, forKey: .kind)) ?? .term
        note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        pack = try values.decodeIfPresent(String.self, forKey: .pack) ?? ""
        voice = try values.decodeIfPresent([Float].self, forKey: .voice)
        voiceCount = try values.decodeIfPresent(Int.self, forKey: .voiceCount)
        // An unreadable profile must never cost the user the entry itself.
        profile = (try? values.decodeIfPresent(VoiceProfile.self, forKey: .profile)) ?? nil
        formerNames = try values.decodeIfPresent([String].self, forKey: .formerNames)
    }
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
        for text: String, terms: [VocabularyTerm], limit: Int = 12, describe: Bool = false,
        isEveryday: (String) -> Bool = { _ in false }
    ) -> [String] {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { key(String($0)) }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let everyday = words.map(isEveryday)

        var scored: [(text: String, score: Double)] = []
        func line(_ term: VocabularyTerm) -> String {
            guard describe, let hint = term.kind.hint else { return term.text }
            return "\(term.text) (\(hint))"
        }
        for term in terms where term.enabled {
            var best = 0.0
            for spelling in ([term.text] + term.aliases).map(key) where spelling.count >= 3 {
                best = max(best, bestMatch(of: spelling, in: words, everyday: everyday))
                if best == 1 { break }
            }
            if best > 0 { scored.append((line(term), best)) }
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

/// Recognizing a voice heard before. A voice print is a list of numbers
/// that is close to another print of the same person's voice.
enum VoicePrints {
    /// Prints closer than this are taken to be the same person. On test
    /// calls the same voice in two recordings measured about 0.3, two
    /// different voices 1.0 to 1.3, and two voices the separation had mixed
    /// into one 0.6 to 0.7. A wrong name is worse than no name, so the line
    /// sits below the mixed case.
    static let sameVoice: Float = 0.5

    static func normalized(_ vector: [Float]) -> [Float] {
        let length = vector.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? vector.map { $0 / length } : vector
    }

    /// 1 for the same direction, 0 for unrelated. Both prints must be unit length.
    static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return -1 }
        var sum: Float = 0
        for index in a.indices { sum += a[index] * b[index] }
        return sum
    }

    /// 0 for the same direction, 2 for opposite. Infinite when they cannot be compared.
    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        let x = normalized(a)
        let y = normalized(b)
        var sum: Float = 0
        for index in x.indices { sum += (x[index] - y[index]) * (x[index] - y[index]) }
        return sum.squareRoot()
    }

    /// Adds one more hearing of a voice to its print.
    static func merged(_ old: [Float]?, count: Int, with new: [Float]) -> [Float] {
        guard let old, old.count == new.count, count > 0 else { return normalized(new) }
        let fresh = normalized(new)
        let weight = Float(min(count, 8))
        return normalized(old.indices.map { (old[$0] * weight + fresh[$0]) / (weight + 1) })
    }

    /// Which known person each voice is, closest pairs first. Each person is
    /// one voice at most, and a voice that is close to two people is left
    /// for the user to name.
    static func match(_ voices: [String: [Float]], people: [VocabularyTerm]) -> [String: VocabularyTerm] {
        var pairs: [(voice: String, person: VocabularyTerm, distance: Float)] = []
        for (key, voice) in voices {
            let near = people.compactMap { person -> (VocabularyTerm, Float)? in
                guard let print = person.voice else { return nil }
                let distance = distance(voice, print)
                return distance < sameVoice ? (person, distance) : nil
            }.sorted { $0.1 < $1.1 }
            guard let best = near.first else { continue }
            if near.count > 1, near[1].1 - best.1 < 0.1 { continue }
            pairs.append((key, best.0, best.1))
        }
        var result: [String: VocabularyTerm] = [:]
        var taken = Set<String>()
        for pair in pairs.sorted(by: { $0.distance < $1.distance }) where !taken.contains(pair.person.id) {
            result[pair.voice] = pair.person
            taken.insert(pair.person.id)
        }
        return result
    }
}

/// Finds what the user changed when they edited a delivered dictation, so
/// Sotto can offer to always write it that way.
enum Corrections {
    struct Change: Identifiable, Hashable {
        /// What Sotto wrote.
        let heard: String
        /// What the user changed it to.
        let wanted: String
        var id: String { heard + "\u{1F}" + wanted }
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"()[]\u{201C}\u{201D}"))
        }.filter { !$0.isEmpty }
    }

    /// Replacements of one to three words by one to three words that still
    /// sound alike. A sentence that was reworded is not a spelling lesson.
    /// `isEveryday` says whether a word is ordinary English: a change between
    /// two ordinary words ("there" to "their") is grammar, not vocabulary.
    static func changes(from old: String, to new: String, isEveryday: (String) -> Bool) -> [Change] {
        let before = words(old)
        let after = words(new)
        guard !before.isEmpty, !after.isEmpty else { return [] }
        let difference = after.difference(from: before)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var result: [Change] = []
        var i = 0
        var j = 0
        while i < before.count || j < after.count {
            let gone = i < before.count && removed.contains(i)
            let added = j < after.count && inserted.contains(j)
            guard gone || added else {
                i += 1
                j += 1
                continue
            }
            var heard: [String] = []
            var wanted: [String] = []
            while i < before.count, removed.contains(i) {
                heard.append(before[i])
                i += 1
            }
            while j < after.count, inserted.contains(j) {
                wanted.append(after[j])
                j += 1
            }
            guard (1...3).contains(heard.count), (1...3).contains(wanted.count) else { continue }
            let heardText = heard.joined(separator: " ")
            let wantedText = wanted.joined(separator: " ")
            let a = VocabularyText.key(heardText)
            let b = VocabularyText.key(wantedText)
            guard a.count >= 2, b.count >= 3, a != b || heardText != wantedText else { continue }
            // Same letters, different casing or spacing: always a spelling preference.
            let soundsAlike = a == b || VocabularyText.similarity(a, b) >= 0.4
            let ordinary = wanted.allSatisfy { isEveryday($0.lowercased()) } && wantedText == wantedText.lowercased()
            guard soundsAlike, !ordinary else { continue }
            let change = Change(heard: heardText, wanted: wantedText)
            if !result.contains(change) { result.append(change) }
        }
        return result
    }

    /// The directory entries that teach these changes: the wanted spelling as
    /// the word, what Sotto wrote as a misheard spelling. An existing entry
    /// gains the spelling instead of being duplicated.
    static func terms(for changes: [Change], existing: [VocabularyTerm], isEveryday: (String) -> Bool)
        -> [VocabularyTerm]
    {
        var result: [String: VocabularyTerm] = [:]
        for change in changes {
            let key = VocabularyText.key(change.wanted)
            var term = result[key] ?? existing.first { $0.key == key }
                ?? VocabularyTerm(
                    text: change.wanted, source: .corrections,
                    fixCase: !change.wanted.lowercased().split(separator: " ").allSatisfy { isEveryday(String($0)) })
            term.aliases = mergeAliases(term.aliases, [change.heard], excluding: term.text)
            term.enabled = true
            result[key] = term
        }
        return Array(result.values)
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

    /// A word with a meaning in lowercase: "will" and "mark", but not "dana",
    /// which `isEverydayWord` counts because first names are in its lists.
    nonisolated static func isOrdinary(_ word: String) -> Bool { lowercaseWords.contains(word) }

    nonisolated private static let lowercaseWords: Set<String> = {
        let text = (try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8)) ?? ""
        return Set(text.split(whereSeparator: \.isNewline).filter { $0.first?.isLowercase == true }.map { String($0) })
    }()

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
