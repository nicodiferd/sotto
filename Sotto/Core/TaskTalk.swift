import Foundation

/// Finds in what somebody said what may be something to do later. Only ever a
/// maybe: "I will send the offer" is one, "I'll just put that there" and "I'll
/// show you the next slide" are talk about the meeting itself.
///
/// What is shown is a piece of what was said. Words are only left away, never
/// added or changed.
enum TaskTalk {
    struct Line {
        var id: String
        var isMine: Bool
        var text: String
    }

    struct Found: Equatable {
        /// The line it was said in, and the one with the yes when somebody else asked.
        var lines: [String]
        var text: String
        var quote: String
    }

    static func find(_ lines: [Line]) -> [Found] {
        var found: [Found] = []
        for (at, line) in lines.enumerated() {
            if line.isMine {
                for sentence in sentences(line.text) {
                    if let text = promised(sentence) { found.append(Found(lines: [line.id], text: text, quote: sentence)) }
                }
            } else if let next = lines[(at + 1)...].first(where: { $0.text.wordCount > 0 }), next.isMine, saysYes(next.text) {
                for sentence in sentences(line.text).suffix(2) {
                    if let text = asked(sentence) { found.append(Found(lines: [line.id, next.id], text: text, quote: sentence)) }
                }
            }
        }
        // The same words twice in one meeting are one.
        var seen = Set<String>()
        return found.filter { seen.insert($0.text.lowercased()).inserted }
    }

    /// For a task of the notes: "present the agenda", "show the next slide". Its
    /// first word alone decides nothing, the notes know more than one line.
    static func isAboutTheMeeting(_ text: String) -> Bool {
        text.range(of: meeting, options: [.regularExpression, .caseInsensitive]) != nil || text.range(of: here, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether the lines say in plain words that `who` does it: "I will" or "I
    /// have to" with the task's own verb, their name with it, or "can you" and a
    /// yes. The notes of the small model make a task of every "we could".
    static func isTakenOn(_ task: String, by who: String, _ lines: [(speaker: String, text: String)], cited: Set<Int>) -> Bool {
        let said = words(task).drop { ["will", "to", "please"].contains($0) }
        guard let verb = said.first else { return false }
        let plain = said.joined(separator: " ")
        if let need = either[verb] {
            guard plain.range(of: need, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        } else if talk.contains(verb) { return false }
        let key = SearchText.nameKey(who)
        let names = Set(words(who))
        for at in cited.sorted() where lines.indices.contains(at) {
            let line = lines[at]
            for sentence in sentences(line.text) {
                func isVerb(_ range: Range<String.Index>) -> Bool {
                    words(String(sentence[range.upperBound...])).drop { fillers.contains($0) || $0 == "i" || $0 == "will" }.first.map { AskCheck.alike($0, verb) } ?? false
                }
                func find(_ pattern: NSRegularExpression) -> [Range<String.Index>] {
                    pattern.matches(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)).compactMap { Range($0.range, in: sentence) }
                }
                if SearchText.nameKey(line.speaker) == key {
                    if !sentence.hasSuffix("?"), find(promise).contains(where: isVerb) { return true }
                } else {
                    let isNamed = !names.isDisjoint(with: words(sentence))
                    if isNamed, find(naming).contains(where: isVerb) { return true }
                    if find(asking).contains(where: isVerb), isNamed || lines[(at + 1)...].first.map({ SearchText.nameKey($0.speaker) == key && saysYes($0.text) }) ?? false { return true }
                }
            }
        }
        return false
    }

    private static let naming = try! NSRegularExpression(pattern: #"\b(?:will|has to|have to|needs to|need to|is going to|are going to|can|could|should|to|please|\p{L}+[\u2019']ll)\b"#, options: .caseInsensitive)

    private static let meeting =
        #"^(present|introduce|recap|begin|start|open|close|continue|explain|describe|go through|go over|walk through|summari[sz]e|discuss|show|draw|take notes|take (the )?minutes)\b(?!.*\b(by|before|until|tomorrow|(mon|tues|wednes|thurs|fri|satur|sun)day|next (week|month))\b)"#

    // MARK: A promise

    private static let promise = try! NSRegularExpression(
        pattern: #"\b(?:i will|i[\u2019']ll|i shall|i promise to|i am going to|i[\u2019']m going to|i[\u2019']m gonna|i can take care of|i have to|i need to|i[\u2019']ve got to|let me (?=check|find|ask|send|look|write|call))\b"#,
        options: .caseInsensitive)

    /// What a sentence with "I will" promises, as a piece of it, or nil.
    static func promised(_ sentence: String) -> String? {
        guard sentence.utf8.count >= 12, !sentence.hasSuffix("?"), ".!".contains(sentence.last ?? "?"),
            // "If it holds, I will send it": nobody knows yet.
            words(sentence).prefix(3).allSatisfy({ !["if", "unless", "suppose"].contains($0) })
        else { return nil }
        let places = promise.matches(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)).compactMap { Range($0.range, in: sentence) }
        return places.lazy.compactMap { promised(sentence, at: $0) }.first
    }

    private static func promised(_ sentence: String, at place: Range<String.Index>) -> String? {
        let before = words(String(sentence[..<place.lowerBound]).split(separator: ",").last.map(String.init) ?? "")
        let near = before.split(omittingEmptySubsequences: false, whereSeparator: { ["so", "but", "and", "because", "then"].contains($0) }).last ?? []
        guard !near.suffix(8).contains(where: doubts.contains) else { return nil }
        return piece(sentence[place.upperBound...])
    }

    private static let doubts: Set<String> = [
        "if", "whether", "unless", "said", "says", "told", "dont", "doubt", "not", "doesnt", "didnt", "hope", "wish", "maybe", "he", "she", "they", "what", "when", "where", "how", "which", "why",
        "who", "until", "before", "after", "while", "as", "that", "things", "thing", "something", "everything", "all",
    ]

    // MARK: Asked, and a yes

    private static let asking = try! NSRegularExpression(
        pattern: #"^(?:\p{L}+, |(?:so|and|okay|then|maybe),? )*(?:(?:can|could|will|would) you(?: please)?|please|i (?:want|need|would like) you to|i[\u2019']d like you to|you (?:will have to|have to|need to))\b"#, options: .caseInsensitive)

    static func asked(_ sentence: String) -> String? {
        guard sentence.utf8.count >= 12, let match = asking.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)), let place = Range(match.range, in: sentence),
            ".!?".contains(sentence.last ?? " ") else { return nil }
        return piece(sentence[place.upperBound...])
    }

    private static func saysYes(_ text: String) -> Bool {
        let words = words(text)
        guard !words.prefix(6).contains(where: ["no", "not", "but", "cant", "dont", "wont", "already", "did"].contains) else { return false }
        return words.prefix(3).contains { ["yes", "yeah", "yep", "sure", "okay", "ok", "course", "absolutely", "definitely", "will", "ill"].contains($0) }
    }

    // MARK: The piece

    private static let fillers: Set<String> = [
        "uh", "um", "er", "erm", "uhm", "hmm", "mm", "then", "now", "also", "definitely", "certainly", "probably", "quickly", "please", "actually", "maybe", "basically", "like", "have", "to", "go", "and", "try",
        "make", "sure", "ahead", "still", "first",
    ]

    /// What people do with the meeting itself, or do not do at all.
    private static let talk: Set<String> = [
        "show", "start", "begin", "go", "recap", "review", "present", "introduce", "switch", "let", "leave", "hope", "move", "open", "close", "read", "explain", "repeat", "continue", "finish", "stop",
        "be", "say", "tell", "admit", "see", "pass", "think", "guess", "assume", "agree", "mention", "point", "summarize", "summarise", "describe", "talk", "speak", "discuss", "come", "get", "give", "take",
        "have", "do", "try", "keep", "wait", "sit", "stay", "just", "skip", "run", "turn", "put", "draw", "erase", "press", "click", "scroll", "share", "mute", "hand", "hold", "interrupt", "ask", "answer", "know", "like",
        "want", "need", "love", "hate", "believe", "remember", "forget", "bet", "miss", "use", "end", "happen", "vote", "pick", "choose", "go", "use", "play", "sing", "die", "live", "buy", "eat", "drink", "lose", "win",
        "note", "bring", "address", "cover", "focus", "concentrate", "stick", "propose", "suggest", "vote", "second", "listen", "hear", "look", "watch", "wrap", "conclude", "propose", "disagree", "rate", "score", "type", "save", "copy",
        "act", "zoom", "step", "set", "add", "list", "join", "state", "change", "imagine", "anticipate", "briefly", "receive", "offer", "manage", "rub", "pull", "push", "switch", "assign", "input", "s", "f", "nominate", "recommend", "provide", "delegate",
    ]

    /// Among those, what is a task with something concrete behind it: "ask Marek about the glass".
    private static let either: [String: String] = [
        "ask": #"^ask (?!you|everyone|everybody|one|another|a question|the question|that|it)\S+"#,
        "tell": #"^tell (?!you|us|everyone|everybody|that|it|a )\S+"#,
        "bring": #"^bring (?!up|back|it up|this up|that up)\S+"#,
        "buy": #"^buy (?!it|that|one|this|a )\S+"#,
        "get": #"^get (?:.* (?:approved|signed|fixed|ready|done|finished|repaired|printed)\b|back to \S+|in touch|hold of|the \S+ (?:from|to|ready|done)|you (?:the|a|that|some)|a quote|quotes)"#,
        "give": #"^give (?!you|it|that|this|everyone|us|a )\S+ (?:the|a|that|this|those|these|some|my|our|notice)"#,
        "take": #"^take (?:care of|over|on|home)"#,
        "look": #"^look (?:into|up|for)"#,
        "review": #"^review (?:the|your|his|her|their|\S+[\u2019']s) (?!agenda|minutes|slides?)"#,
        "finish": #"^finish (?:the|my|our|writing) (?!meeting|slides?|presentation|this)"#,
        "share": #"^share (?:the|my|our) (?!screen|slides?)\S+ .*(?:with|on|in) "#,
        "open": #"^open (?:a|an) (?:ticket|issue|account|case|pull)"#,
        "put": #"^put (?:together|up (?:the|a)|.* (?:on|in|into|to) (?:the|our|my|your) (?:\S+ ){0,2}(?:server|wiki|repo|drive|folder|calendar|project|report|plan|budget|document|contract|offer|website))"#,
        "do": #"^do (?:the|some|a|my|our) (?!same|next|rest|first|last|presentation|introduction|agenda|minutes|quick|little|bit|round|drawing|whiteboard)\S+"#,
        "move": #"^move (?:the|our) .* (?:to|until) "#,
        "run": #"^run (?:the|a|some) (?:tests?|report|numbers|script|migration|backup)"#,
        "come": #"^come (?:back to (?!that|it|this|the)|up with)"#,
        "talk": #"^talk (?:to|with) (?!you|this|that|it|about)\S+"#,
        "speak": #"^speak (?:to|with) (?!you|this|that|it|about)\S+"#,
        "discuss": #"^discuss (?:it|this|that|the .*) with \S+"#,
        "read": #"^read (?:through|the (?!agenda|minutes|slide))"#,
        "show": #"^show (?!you|this|that|it|everyone|us|the|some|a )\S+ (?:the|how|what)"#,
        "pick": #"^pick up (?!on|from|where|the pace|that|this|it)\S+"#,
        "save": #"^save (?:the|it|them|this|that) .*(?:to|on|in) "#,
        "copy": #"^copy (?:the|\p{Lu})"#,
        "address": #"^address (?:the|your) .*(?:by|on|before|tomorrow|next)"#,
        "remember": #"^remember to"#,
        "type": #"^type (?:up|out)"#,
        "draw": #"^draw up"#,
        "turn": #"^turn .* into"#,
        "use": #"^$"#,
        "set": #"^set up (?:a|an|the) (?!whiteboard|laptop|projector|presentation)"#,
        "add": #"^add .* to (?:the|our) (?!board|whiteboard|list|slide)\S+"#,
        "join": #"^join (?:the|their) (?!table|meeting)"#,
        "change": #"^change the .* (?:by|before|on|in|to) (?!the|this|that)\S+"#,
        "write": #"^write (?!down|on|it down|that down|this down|very)\S+"#,
        "make": #"^make (?!a note|note|notes|sure|it|that|this|them|some|an example|a p\b)\S+"#,
    ]

    /// `rest` begins right behind "I will". Nil when it is no task, or too short or long to read as one.
    private static func piece(_ rest: Substring) -> String? {
        var rest = rest.drop { $0.isWhitespace || $0 == "," }
        // "Just" is how somebody says that it is done in a second.
        // "I'll I'll yeah I'll send it"
        while let again = rest.range(of: #"^(?:\p{L}+ )?(?:i will|i[\u2019']ll|i need to|i have to|you should|you have to)\b[ ,]*"#, options: [.regularExpression, .caseInsensitive]) { rest = rest[again.upperBound...] }
        while let word = first(rest), fillers.contains(word) || word == "just" {
            if word == "just" { return nil }
            // "I will have it ready", "I will go home": here it is the verb.
            if ["have", "go", "like", "make", "try"].contains(word), !startsOver(rest) { break }
            rest = rest.dropFirst(rest.prefix { !$0.isWhitespace }.count).drop { $0.isWhitespace }
        }
        // Up to where the next thought begins.
        var text = smooth(String(rest))
        if let end = text.range(of: #",? (so|but|because|[\u2019']?cause|and i[\u2019']?|i (?:will|have to|need to)|and then|if|when|while|although|or something|you know|i think|i guess|as well)\b|[,;:?!]| \u2013| - |\.\.\.|\.(?=\s|$)"#, options: [.regularExpression, .caseInsensitive]) {
            text = String(text[..<end.lowerBound])
        }
        text = text.trimmingCharacters(in: .whitespaces)
        let said = words(text)
        guard (3...14).contains(said.count), let verb = said.first else { return nil }
        guard !said.contains(where: ["not", "never", "uh", "um", "er", "erm", "uhm", "nothing"].contains), !isStumbling(said) else { return nil }
        // "I will for industrial design", "I will again be the secretary"
        guard NotesGrammar.words("I will " + text).dropFirst(2).first.map({ ![.preposition, .conjunction, .pronoun, .adverb, .determiner, .number, .interjection].contains($0.kind) }) ?? false else { return nil }
        if let need = either[verb] {
            guard text.range(of: need, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        } else if talk.contains(verb) { return nil }
        // "Right now", "for you guys", "in this meeting": it was done on the spot.
        guard text.range(of: here, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        // Something has to be named: "send it to them" is nothing anybody understands next week.
        guard NotesGrammar.isSomething(text) else { return nil }
        return text
    }

    private static let here =
        #"\b(right (now|here)|now$|(for|in|within|during) (a|one|two|five|ten|the next) (sec|second|seconds|minute|minutes|moment)|in this meeting|(next|this|the|that|my|last|first) (slide|slides|page|agenda|topic|screen|whiteboard|board|presentation|powerpoint|laptop|pen|minutes|mouse)|you guys|here)\b"#

    /// Without the "um" in the middle and a word said twice.
    private static func smooth(_ text: String) -> String {
        var kept: [Substring] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            let plain = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if ["uh", "um", "er", "erm", "uhm", "mm", "hmm"].contains(plain) || (!plain.isEmpty && kept.last?.lowercased() == plain) { continue }
            kept.append(word)
        }
        return kept.joined(separator: " ")
    }

    /// "The the", "a p an issue", "their speci": nobody can read that next week.
    private static func isStumbling(_ words: [String]) -> Bool {
        zip(words, words.dropFirst()).contains { $0 == $1 } || words.contains { $0.count == 1 && !["a", "i"].contains($0) && $0.first!.isLetter } || words.last.map { ["and", "the", "a", "to", "of", "or"].contains($0) } ?? true
    }

    private static func startsOver(_ rest: Substring) -> Bool {
        let next = rest.dropFirst(rest.prefix { !$0.isWhitespace }.count).drop { $0.isWhitespace }
        return first(next).map { ["to", "and", "ahead", "sure"].contains($0) } ?? false
    }

    private static func first(_ text: Substring) -> String? {
        let word = text.prefix { !$0.isWhitespace }.lowercased().trimmingCharacters(in: .punctuationCharacters)
        return word.isEmpty ? nil : word
    }

    private static func words(_ text: String) -> [String] { SearchText.tokens(text).filter { !$0.joined }.map(\.text) }

    /// With their full stop, so that one that was cut off can be told.
    static func sentences(_ text: String) -> [String] {
        var all: [String] = []
        var current = ""
        let letters = Array(text)
        for (at, letter) in letters.enumerated() {
            current.append(letter)
            // "3.5" and "v2.1" go on.
            guard ".?!".contains(letter), at + 1 == letters.count || letters[at + 1].isWhitespace else { continue }
            all.append(current.trimmingCharacters(in: .whitespaces))
            current = ""
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? all : all + [rest]
    }
}
