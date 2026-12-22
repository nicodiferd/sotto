import Foundation

/// Names people say out loud: "Hi, this is Dana", or a reply right after
/// "Dana, what do you think?". Only ever a suggestion. Someone can be talked
/// about, quoted or misheard, so words alone never name a voice.
enum NameClues {
    struct Line {
        var speaker: String
        var start: Double
        var end: Double
        var text: String
    }

    private struct Clue {
        var name: String
        var weight: Double
        var reason: NameSuggestion.Reason
        var quote: String
    }

    /// Suggested names by speaker key. `known` are names worth listening for:
    /// people expected in the meeting and people in the Directory. A name
    /// nobody knows is only taken from someone introducing themselves.
    static func suggestions(
        from lines: [Line], known: [String], unnamed: Set<String>, taken: Set<String>,
        isEveryday: (String) -> Bool
    ) -> [String: NameSuggestion] {
        guard !unnamed.isEmpty else { return [:] }
        // "Dana Lopez" is also just "Dana", when only one known person is.
        var names: [String: String] = [:]
        var clashes = Set<String>()
        for name in known {
            let first = name.split(separator: " ").first.map(String.init) ?? name
            for spelling in Set([VocabularyText.key(name), VocabularyText.key(first)]) where spelling.count >= 2 {
                if let other = names[spelling], other != name { clashes.insert(spelling) }
                names[spelling] = name
            }
        }
        for clash in clashes where !known.contains(where: { VocabularyText.key($0) == clash }) { names[clash] = nil }

        var clues: [String: [Clue]] = [:]
        for (index, line) in lines.enumerated() {
            if unnamed.contains(line.speaker), let said = introduction(in: line.text) {
                if let name = names[VocabularyText.key(said)] {
                    clues[line.speaker, default: []].append(
                        Clue(name: name, weight: 2, reason: .introduced, quote: line.text))
                } else if said.count >= 3, !isEveryday(said) {
                    clues[line.speaker, default: []].append(
                        Clue(name: said, weight: 1.5, reason: .introduced, quote: line.text))
                }
            }
            // Someone is asked by name, and somebody else answers at once.
            guard index + 1 < lines.count else { continue }
            let reply = lines[index + 1]
            guard reply.speaker != line.speaker, unnamed.contains(reply.speaker), reply.start - line.end < 3,
                let asked = addressed(in: line.text, names: names)
            else { continue }
            clues[reply.speaker, default: []].append(
                Clue(name: asked, weight: 1, reason: .addressed, quote: line.text))
        }

        var totals: [(speaker: String, name: String, weight: Double, clue: Clue)] = []
        for (speaker, found) in clues {
            let byName = Dictionary(grouping: found, by: \.name)
                .map { (name: $0.key, weight: $0.value.reduce(0) { $0 + $1.weight }, clues: $0.value) }
                .sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }
            guard let best = byName.first, !taken.contains(VocabularyText.key(best.name)),
                byName.count < 2 || best.weight >= byName[1].weight * 2,
                let clue = best.clues.max(by: { $0.weight < $1.weight })
            else { continue }
            // One answer after a name can be chance; it takes two, or an introduction.
            guard best.weight >= 1.5 else { continue }
            totals.append((speaker, best.name, best.weight, clue))
        }
        // One name goes to one voice: the one with the most behind it, or nobody.
        var result: [String: NameSuggestion] = [:]
        for (_, rivals) in Dictionary(grouping: totals, by: \.name) {
            let ranked = rivals.sorted { $0.weight > $1.weight }
            if ranked.count > 1, ranked[0].weight < ranked[1].weight * 1.5 { continue }
            result[ranked[0].speaker] = NameSuggestion(
                name: ranked[0].name, reason: ranked[0].clue.reason, quote: excerpt(ranked[0].clue.quote))
        }
        return result
    }

    /// "this is Dana", "my name is Dana", "I'm Dana", "Dana here", "Dana speaking".
    static func introduction(in text: String) -> String? {
        for regex in introductions {
            guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                let range = Range(match.range(at: 1), in: text)
            else { continue }
            return String(text[range])
        }
        return nil
    }

    private static let introductions: [NSRegularExpression] = {
        let name = "(\\p{Lu}[\\p{L}'\u{2019}\\-]+)"
        return [
            "(?i:\\bmy name(?:'s|\u{2019}s| is)) \(name)",
            "(?i:(?:^|[.,!?] ?|\\b(?:hi|hey|hello)[,.!]? ?(?:everyone|everybody|all|guys)?[,.!]? ?)(?:this is|it's|it\u{2019}s|i'm|i\u{2019}m|i am)) \(name)(?=[.,!?]|$| (?:here|from|and|speaking)\\b)",
            "(?:^|[.!?] )\(name) (?i:here|speaking)(?=[.,!?]|$)",
        ].compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    /// A known name used to hand someone the floor: at the start or the end of
    /// a question, or in "over to you, Dana".
    static func addressed(in text: String, names: [String: String]) -> String? {
        let sentences = text.split(whereSeparator: { ".!?".contains($0) })
        guard let last = sentences.last else { return nil }
        let isQuestion = text.trimmingCharacters(in: .whitespaces).hasSuffix("?")
        let handsOver = text.range(of: "over to you|go ahead|your turn|what about you|you go", options: [.regularExpression, .caseInsensitive]) != nil
        guard isQuestion || handsOver else { return nil }
        let parts = last.split(separator: ",").map { VocabularyText.key(String($0)) }
        // Set apart by commas: "Dana, what do you think?", "What do you think, Dana?"
        for part in [parts.first, parts.last].compactMap({ $0 }) where parts.count > 1 {
            if let name = names[part] { return name }
        }
        // A question that is only the name: "Dana?"
        if parts.count == 1, let name = names[parts[0]] { return name }
        // "What about you Dana?"
        let words = last.split(separator: " ").map { VocabularyText.key(String($0)) }
        if words.count >= 3, let end = words.last, let name = names[end],
            ["you", "think", "ahead", "turn"].contains(words[words.count - 2])
        {
            return name
        }
        return nil
    }

    private static func excerpt(_ text: String) -> String {
        text.count <= 120 ? text : String(text.prefix(117)) + "..."
    }
}
