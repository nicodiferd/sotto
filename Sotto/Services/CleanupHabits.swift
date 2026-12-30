import Foundation

/// The owner's own corrections as examples. They are shown to the model after
/// the fixed part of the prompt, and only as a way of writing: no word of them
/// may turn up in a result unless the same correction applies.
enum CleanupHabits {
    typealias Example = CleanupRequest.Example

    /// Up to three past corrections that share the most telling words with the
    /// text, or that corrected something the text does as well.
    static func pick(_ past: [Example], for text: String, limit: Int = 3) -> [Example] {
        let words = Set(SpokenWords.read(text).filter { $0.kind != .filler }.map(\.key))
        guard !words.isEmpty else { return [] }
        let scored = past.compactMap { example -> (Example, Double)? in
            let said = SpokenWords.read(example.said)
            // A whole new text says nothing about a way of writing.
            guard example.said != example.wanted, said.count < 80, !changes(example).isEmpty || layout(example) else { return nil }
            let telling = Set(said.filter { $0.kind == .content }.map(\.key))
            var score = Double(telling.intersection(words).count) / Double(max(telling.count, 4))
            // The corrected words themselves are said again.
            if changes(example).contains(where: { !$0.lost.isEmpty && $0.lost.allSatisfy(words.contains) }) { score += 2 }
            return score > 0.2 ? (example, score) : nil
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    struct Change: Equatable, Sendable {
        var lost: [String]
        var added: [String]
    }

    /// "pull request" became "PR". Only short swaps: what was added or taken
    /// out belongs to that one text.
    static func changes(_ example: Example) -> [Change] {
        let a = SpokenWords.read(example.said), b = SpokenWords.read(example.wanted)
        var result: [Change] = []
        var (i, j) = (0, 0)
        for (x, y) in SpokenWords.aligned(a, b) + [(a.count, b.count)] {
            let (lost, added) = (a[i..<x], b[j..<y])
            if (1...3).contains(lost.count), (1...3).contains(added.count),
                !(lost + added).contains(where: { $0.kind == .number || $0.kind == .negation || CleanupGuard.isSwearing($0.key) }) {
                result.append(Change(lost: lost.map(\.key), added: added.map(\.key)))
            }
            (i, j) = (x + 1, y + 1)
        }
        return result
    }

    /// The same words, set differently: paragraphs, a list, capitals.
    private static func layout(_ example: Example) -> Bool {
        SpokenWords.read(example.said).map(\.key) == SpokenWords.read(example.wanted).map(\.key)
    }

    // MARK: Which corrections count

    /// One stretch that was written another way, as it stands in the texts.
    private struct Swap {
        var heard: String
        var wanted: String
        /// The same letters, cut differently: "data base" and "database".
        var isSame: Bool
        /// A word or a few for a word or a few. More than that was reworded.
        var isShort: Bool
        var key: String { VocabularyText.key(heard) + "\u{1F}" + VocabularyText.key(wanted) }
    }

    private static func swaps(_ example: Example) -> [Swap] {
        let a = SpokenWords.read(example.said), b = SpokenWords.read(example.wanted)
        var result: [Swap] = []
        var (i, j) = (0, 0)
        for (x, y) in SpokenWords.aligned(a, b) + [(a.count, b.count)] {
            if i < x, j < y {
                let (lost, added) = (a[i..<x], b[j..<y])
                func text(_ words: ArraySlice<SpokenWord>, _ whole: String) -> String {
                    String(whole[words.map(\.range.lowerBound).min()!..<words.map(\.range.upperBound).max()!])
                }
                result.append(Swap(
                    heard: text(lost, example.said), wanted: text(added, example.wanted), isSame: lost.map(\.key).joined() == added.map(\.key).joined(),
                    isShort: lost.count <= 3 && added.count <= 3
                        && !(lost + added).contains { $0.kind == .number || $0.kind == .half || $0.kind == .negation || CleanupGuard.isSwearing($0.key) }))
            }
            (i, j) = (x + 1, y + 1)
        }
        return result
    }

    /// "pull request" as "PR": the same words, written short.
    private static func isShortForm(_ swap: Swap) -> Bool {
        func initials(_ text: String) -> String { String(text.split { !$0.isLetter }.compactMap(\.first)).lowercased() }
        let (one, other) = (swap.heard, swap.wanted)
        return one.contains(" ") && other.count >= 2 && initials(one) == other.lowercased() || other.contains(" ") && one.count >= 2 && initials(other) == one.lowercased()
    }

    /// What the rule asks about words.
    struct Known {
        var terms: [VocabularyTerm] = []
        var isEveryday: (String) -> Bool
        /// A name as it is spelled: "Marta", not "Keddy".
        var isName: (String) -> Bool
        /// The word stands in another dictation, where it was left alone.
        var isUsed: (String) -> Bool = { _ in false }
    }

    /// The corrections that may be shown as examples, by the rule every other
    /// fix follows (`FixRule`): the same words in two dictations, and never
    /// another day, number, name or ordinary word. Those are changes of mind,
    /// and next time the first word is the right one. What the owner said
    /// "Always" to is in the Directory and counts at once. The same words set
    /// differently (a space, a capital, a line, initials) are no other word.
    static func usable(_ past: [(example: Example, isNotNow: Bool)], _ known: Known) -> [Example] {
        let all = past.filter { !$0.isNotNow }.map { (example: $0.example, swaps: swaps($0.example)) }
        var times: [String: Int] = [:]
        for one in all { for key in Set(one.swaps.map(\.key)) { times[key, default: 0] += 1 } }
        var answers: [String: Bool] = [:]
        func isRule(_ swap: Swap) -> Bool {
            if let answer = answers[swap.key] { return answer }
            let answer = swap.isSame || swap.isShort && (isShortForm(swap) || isLearned(swap, times[swap.key] ?? 0, known))
            answers[swap.key] = answer
            return answer
        }
        return all.filter { $0.swaps.allSatisfy(isRule) }.map(\.example)
    }

    private static func isLearned(_ swap: Swap, _ times: Int, _ known: Known) -> Bool {
        let (heard, wanted) = (VocabularyText.key(swap.heard), VocabularyText.key(swap.wanted))
        if known.terms.contains(where: { $0.enabled && $0.key == wanted && $0.aliases.contains { VocabularyText.key($0) == heard } }) { return true }
        let change = Corrections.Change(heard: swap.heard, wanted: swap.wanted)
        guard times >= FixRule.enough, !FixRule.isDateOrNumber(change), !(swap.heard + swap.wanted).contains(where: \.isNumber), !FixRule.isPlain(change, isEveryday: known.isEveryday),
            !FixRule.isAnother(swap.heard, than: swap.wanted, terms: known.terms), swap.heard.contains(" ") || !known.isName(swap.heard),
            CleanupGuard.sounds(heard, wanted) else { return false }
        return !known.isUsed(swap.heard)
    }

    @MainActor private static var last: (key: Int, examples: [Example])?

    /// The same from what is stored. Nothing is deleted: a correction that does
    /// not count today may once the same fix was made again.
    @MainActor
    static func usable(_ store: Store) -> [Example] {
        guard !store.corrections.isEmpty else { return [] }
        let standing = store.standingCorrections
        var hasher = Hasher()
        for one in standing { hasher.combine(one.delivered); hasher.combine(one.wanted); hasher.combine(one.isNotNow) }
        for term in store.terms { hasher.combine(term.text); hasher.combine(term.aliases); hasher.combine(term.enabled) }
        hasher.combine(store.items.count)
        let key = hasher.finalize()
        if let last, last.key == key { return last.examples }
        let ids = store.corrections.map(\.id)
        let examples = usable(
            standing.map { (Example(said: $0.delivered, wanted: $0.wanted), $0.isNotNow == true) },
            Known(terms: store.terms, isEveryday: English.isEverydayWord, isName: English.isNameSpelling, isUsed: { store.isInHistory($0, except: ids) }))
        last = (key, examples)
        return examples
    }

    static func message(_ examples: [Example]) -> String {
        guard !examples.isEmpty else { return "" }
        return "<corrections>\nThe speaker corrected earlier texts like this. Where the same spelling, word or layout comes up in the transcript, write it the corrected way. "
            + "Everything else in here belongs to other texts and is never copied.\n"
            + examples.map { "before: \($0.said)\nafter: \($0.wanted)" }.joined(separator: "\n\n") + "\n</corrections>\n"
    }
}
