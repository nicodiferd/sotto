import Foundation
import NaturalLanguage

/// Whose verb is it? Asked of a sentence instead of keeping lists of the ways
/// to say something else: "I will send it" and "I will ask Marek to send it"
/// have the same words, and only in the first "send" is mine.
enum NotesGrammar {
    struct Word {
        var text: String
        var lemma: String
        var kind: NLTag?
        /// A comma or the like in front of it.
        var isApart: Bool
        var range: Range<String.Index>

        var isVerb: Bool { kind == .verb }
        /// "went", "sent", "reported": the word is another form, and not the one with an s or ing.
        var isPast: Bool { isVerb && !["am", "are", "is"].contains(text) && ![lemma, lemma + "s", lemma + "es", lemma.dropLast() + "ies"].contains(text) && !text.hasSuffix("ing") }
        /// "send", as after "to" or "will".
        var isPlain: Bool { isVerb && text == lemma }
    }

    static func words(_ text: String) -> [Word] {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = text
        let all = text.startIndex..<text.endIndex
        tagger.setLanguage(.english, range: all)
        var found: [Word] = []
        tagger.enumerateTags(in: all, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]) { tag, range in
            let word = text[range].lowercased()
            let gap = text[(found.last?.range.upperBound ?? text.startIndex)..<range.lowerBound]
            found.append(Word(
                text: word, lemma: tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue.lowercased() ?? word, kind: tag,
                isApart: gap.contains { !$0.isWhitespace }, range: range))
            return true
        }
        return found
    }

    /// "I'll" and "gonna" in full, so that every verb is a word.
    static func plain(_ text: String) -> String {
        [("\u{2019}", "'"), ("'ll\\b", " will"), ("\\b([Ii])'m\\b", "$1 am"), ("'re\\b", " are"), ("'ve\\b", " have"), ("\\bgonna\\b", "going to"), ("\\bgotta\\b", "got to")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
    }

    /// Who a verb belongs to, and the words in between: for "send" in "I will
    /// go and send it" that is "I" and "will go and". Nil when nobody is named: "Please send it".
    static func subject(of verb: Int, in words: [Word]) -> (at: Int?, group: [Int]) {
        var (at, group) = (verb - 1, [Int]())
        var last = verb
        while at >= 0 {
            // "Marek, can you", "if it works, send it"
            if words[last].isApart { return (nil, group) }
            let word = words[at]
            if word.kind == .adverb || word.text == "please" {
                last = at
                at -= 1
            } else if word.isVerb || word.text == "to" || word.text == "not" {
                group.insert(at, at: 0)
                last = at
                at -= 1
            } else if word.text == "and" || word.text == "or" {
                // The same one does both: "I will check the text and send it".
                guard let other = words[..<at].lastIndex(where: \.isVerb) else { return (nil, group) }
                group.insert(other, at: 0)
                last = other
                at = other - 1
            } else {
                return (at, group)
            }
        }
        return (nil, group)
    }

    /// Whether there is a noun or a name in it: "send it to them" has none.
    static func isSomething(_ text: String) -> Bool {
        words(text).dropFirst().contains { ($0.kind == .noun || [.personalName, .placeName, .organizationName].contains($0.kind)) && !["thing", "things", "stuff", "something", "everything", "bit", "lot", "way", "one", "guys"].contains($0.text) }
    }

    // MARK: Whose task

    enum Taking: Equatable {
        /// The verb of the task, promised by the speaker.
        case own
        /// "I will", "I'll do that": what it is about is said beside it.
        case points
        /// Another verb, and only one: what was promised.
        case otherWords(String)
        case no
    }

    private static let doing: Set<String> = ["do", "take", "handle"]

    /// What the speaker of `sentence` takes on of a task that begins with `verb`.
    /// `isAsked` makes "I can" count. `others` are the people named who are not in the task.
    static func taking(_ sentence: String, _ verb: String, isAsked: Bool, isOther: (String) -> Bool, alike: (String, String) -> Bool) -> Taking {
        let text = plain(sentence)
        let words = words(text)
        func isSpeaker(_ at: Int) -> Bool { ["i", "we"].contains(words[at].text) || (words[at].text == "me" && at > 0 && words[at - 1].text == "let") }
        func isPromised(_ at: Int) -> Bool {
            let (subject, group) = subject(of: at, in: words)
            guard let subject, isSpeaker(subject) else { return false }
            // "We" is one person's word only when nobody else is named with it.
            if words[subject].text == "we", words.contains(where: { isOther(String(text[$0.range])) }) { return false }
            // "I thought I will", "she said we will": told, not promised. "If you want I will" is one.
            if words[subject].text != "me" {
                var at = subject
                while at > 0, !words[at].isApart, !["and", "but", "so"].contains(words[at - 1].text) { at -= 1 }
                let before = words[at..<subject]
                // "I think I will" is still my word, "I thought" and "they think" are not.
                if let told = before.lastIndex(where: \.isVerb), !before.contains(where: { ["if", "when", "once"].contains($0.text) }),
                    words[told].isPast || !(self.subject(of: told, in: words).at.map { ["i", "we"].contains(words[$0].text) } ?? false) { return false }
            }
            if words[subject].text == "me" { return true }
            let said = group.map { words[$0].text }
            switch said.first {
            case nil: return words[at].text == "take"
            case "will", "shall": return true
            case "need", "have", "got", "promise": return said.contains("to")
            case "am", "are": return said.starts(with: [said[0], "going", "to"])
            case "can", "could", "should", "must": return isAsked
            default: return false
            }
        }
        func isTask(_ at: Int) -> Bool { words[at].isVerb && (alike(words[at].text, verb) || alike(words[at].lemma, verb)) }
        let verbs = words.indices.filter { words[$0].isVerb }
        let said = verbs.filter(isTask)
        // "I will send it, but Marek does it": somebody else is named for the same.
        let isHandedOver = verbs.contains { at in
            guard isTask(at) || (doing.contains(words[at].lemma) && at + 1 < words.count && ["it", "that", "this"].contains(words[at + 1].text)), let who = subject(of: at, in: words).at else { return false }
            return ["you", "he", "she", "they"].contains(words[who].text) || isOther(String(text[words[who].range]))
        }
        if !said.isEmpty { return said.contains(where: isPromised) && !isHandedOver ? .own : .no }

        // The verb that was promised is the last one of its group.
        let promised = verbs.filter { at in isPromised(at) && !verbs.contains { $0 > at && subject(of: $0, in: words).group.contains(at) } }
        guard let first = promised.first else {
            let short = #"\b((i|we) (will|shall\#(isAsked ? "|can|could|should|must" : ""))|leave (it|that) to me|on me|i do that|i take (it|that|this)\#(isAsked ? "|mine" : ""))\b"#
            let isShort = text.range(of: short, options: [.regularExpression, .caseInsensitive]) != nil
                // "We will ask Marek about it" says what, and it is not this.
                && !verbs.contains { at in subject(of: at, in: words).group.contains { ["will", "shall", "can", "could", "should", "must"].contains(words[$0].text) } }
            return isShort && !isHandedOver ? .points : .no
        }
        if isHandedOver { return .no }
        let rest = words[(first + 1)...]
        if doing.contains(words[first].lemma), !rest.contains(where: { $0.kind == .noun && !NotesDates.isDay($0.text) }) { return .points }
        // "I will ask the lawyers to mail it": what was promised is only the asking.
        if rest.indices.contains(where: { words[$0].isVerb && words[$0 - 1].kind != .determiner }) { return .no }
        return .otherWords(String(text[words[first].range.lowerBound...]))
    }

    /// Whether somebody else's sentence gives the task to `names`, or to "you".
    /// Nil when its verb is not in there.
    static func giving(_ sentence: String, _ verb: String, names: Set<String>, alike: (String, String) -> Bool) -> (byName: Bool, toYou: Bool)? {
        let words = words(plain(sentence))
        let said = words.indices.filter { words[$0].isVerb && (alike(words[$0].text, verb) || alike(words[$0].lemma, verb)) }
        guard !said.isEmpty else { return nil }
        var result = (byName: false, toYou: false)
        for at in said {
            guard let who = subject(of: at, in: words).at else {
                result.toYou = true
                continue
            }
            if words[who].text == "you" { result.toYou = true }
            // "Jonas, can we test that?" asks Jonas.
            if words[who].text == "we", words.count > 1, names.contains(words[0].text), words[1].isApart { result.byName = true }
            // "Dana and Marek have to"
            var part = who
            while part >= 0 {
                if names.contains(words[part].text) { result.byName = true }
                guard part >= 2, words[part - 1].text == "and" else { break }
                part -= 2
            }
        }
        return result
    }

    // MARK: Whose day

    /// Whether the day at the end of a row is when the row happens. Only then:
    /// "send it by Friday", "the shop opens on Friday". Never when another verb
    /// stands in between, or one in the past: "find out why it broke on Friday".
    /// `row` ends with the word in front of the day.
    static func isWhen(_ row: String, _ before: String, isTask: Bool) -> Bool {
        let words = words(row)
        guard !words.isEmpty else { return false }
        // A task begins with its verb, whatever the tagger makes of "mail" and "fix".
        let main = isTask ? 0 : words.firstIndex(where: \.isVerb)
        guard let main, !words[main].isPast else { return false }
        for at in words.indices.dropFirst(main + 1) where words[at].isVerb {
            let previous = words[at - 1]
            // "will be paid", "and have it ready", "the signed contract"
            guard previous.isVerb || (words[at].isPlain && ["to", "and", "or"].contains(previous.text)) || previous.kind == .determiner else { return false }
        }
        if ["by", "until", "before"].contains(before) { return true }
        // "On Friday" can be the day of anything in the row, except right behind its verb.
        return before == "on" && words.count - 1 == words.lastIndex(where: { $0.isVerb }) ?? main
    }
}
