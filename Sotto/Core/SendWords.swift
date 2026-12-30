import Foundation

/// "Send it" or "press enter" as the very last words of a dictation. The words
/// are taken out, and Return is pressed once the text has arrived.
///
/// Sentences that only talk about it are far more common than the command, so
/// it has to stand on its own: after the end of a sentence or a clear pause.
enum SendWords {
    private static let exact = ["send it", "press enter", "press return", "hit enter", "hit return"]
    /// What the speech model makes of them.
    private static let misheard = [
        "sent it", "send it in", "sand it", "send hit", "cent it", "presenter", "press center", "press and enter", "pressenter", "press inter", "precenter",
        "present her", "press end her", "press enters", "hit center", "press returned",
    ]
    /// Words in front that make it part of a sentence.
    private static let joiners: Set<String> = [
        "and", "or", "to", "then", "just", "please", "not", "don't", "dont", "never", "the", "a", "an", "should", "can", "could", "will", "would",
        "must", "you", "i", "we", "they", "he", "she", "it", "let's", "lets", "when", "before", "after", "if", "by", "is", "was", "of", "say",
        "says", "said", "saying", "called", "our", "my", "your", "this", "that", "with", "for", "new", "also", "now", "always", "must",
    ]

    private static let conditions: Set<String> = ["if", "when", "once", "unless", "until"]

    /// The pause that sets the command apart, in seconds.
    static let pause = 0.35

    /// The text without the command, or nil when there is none. `words` are
    /// the times of the words of `text`, when they are known.
    static func strip(_ text: String, words: [WordTime] = []) -> String? {
        let parts = text.split(whereSeparator: \.isWhitespace)
        let plain = parts.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"\u{201C}\u{201D}")) }
        for phrase in (exact + misheard).sorted(by: { $0.count > $1.count }) {
            let wanted = phrase.split(separator: " ").map(String.init)
            // On its own there is nothing to paste, so nothing to send.
            guard plain.count > wanted.count, Array(plain.suffix(wanted.count)) == wanted else { continue }
            let at = plain.count - wanted.count
            func ends(_ index: Int) -> Bool { parts[index].last.map { ".!?".contains($0) } ?? false }
            guard ends(at - 1) || !joiners.contains(plain[at - 1]) else { return nil }
            let gap = words.count == parts.count ? words[at].start - words[at - 1].end : 0
            guard ends(at - 1) || gap >= pause else { return nil }
            // "If the tests pass, send it."
            let sentence = (0..<at).reversed().prefix { !ends($0) }.map { plain[$0] }
            guard conditions.isDisjoint(with: sentence) else { return nil }
            return text[..<parts[at - 1].endIndex].trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-"))
        }
        return nil
    }
}
