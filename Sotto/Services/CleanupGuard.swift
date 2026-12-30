import Foundation
import NaturalLanguage

/// Lays what the cleanup wrote beside what was said, word by word, and lets no
/// change of meaning through. Every telling word that was said has to be in
/// the result, have moved, or be explained: taken back out loud, or said again.
///
/// What fails goes back the way it was said: a single word where that is
/// simple, else the whole sentence. In doubt the words stay as they were
/// spoken, a missed improvement is the smaller harm.
enum CleanupGuard {
    enum Reason: String, CaseIterable, Codable {
        case number, name, negation, question, added, lost, passage, swearing, protected
        /// "around", "only", "unless", "more": small words that change a sentence.
        case limit
        /// "I" became "you".
        case person
        /// The half that was taken back is the one that stayed.
        case correction
        /// Two statements became one: the comma or full stop between them is gone.
        case joined
        /// Names changed places, or something was written twice.
        case order
        /// "should" became "will", "was" became "is", or one of them is gone.
        case force
    }

    struct Finding: Equatable {
        var reason: Reason
        /// Words involved. In memory only, for the benchmark on made-up text.
        var words: String
    }

    struct Result {
        var text: String
        var findings: [Finding] = []
        /// Stretches of the cleanup, and how many of them were put back as heard.
        var pieces = 1
        var restored = 0
        /// Stretches where only the words in question were put back.
        var mended = 0
        /// The same stretches as text, for History.
        var kept: [KeptPlace] = []
    }

    /// What is known about the words of a text besides the text.
    struct Knowledge: Equatable, Sendable {
        /// Names in it that are spelled the way names are, in lowercase. Asked of the spell checker, on the main thread.
        var names: Set<String> = []
        /// Directory words that hearing decided against.
        var notMeant: [Transcriber.Swap] = []
    }

    /// Words that can say "forget what I just said".
    private static let cueWords: Set<String> = ["wait", "sorry", "scratch", "correction", "actually", "rather", "mean", "oops", "strike", "never", "make"]

    /// `terms`: spellings the cleanup was told about. One may replace what
    /// sounded like it, and never appears otherwise.
    static func check(
        _ cleaned: String, said: String, terms: [String] = [], protected: [String] = [], style: AppSettings.CleanupStyle = .tidy,
        habits: [CleanupHabits.Change] = [], known: Knowledge = Knowledge()
    ) -> Result {
        let a = SpokenWords.read(said)
        let b = SpokenWords.read(cleaned)
        guard !a.isEmpty, !b.isEmpty else { return Result(text: cleaned) }
        let rules = Rules(
            spellings: terms.map { SpokenWords.read(plainTerm($0)).map(\.key) }.filter { !$0.isEmpty }, protected: protected, style: style, habits: habits,
            known: known, language: language(said))
        let cuts = whole(pieces(a, b, SpokenWords.aligned(a, b), said: said, cleaned: cleaned), protected, said)
        var result = Result(text: "", pieces: cuts.count)
        func keep(_ kept: String, _ offered: String, _ findings: [Judged]) {
            // Putting it back may come to the same text.
            guard kept != offered else { return }
            let reasons = Reason.allCases.filter { reason in findings.contains { $0.finding.reason == reason } }
            result.kept.append(KeptPlace(kept: kept, offered: offered, reasons: reasons.map(\.rawValue)))
        }
        for (index, piece) in cuts.enumerated() {
            let from = String(said[piece.said]), to = String(cleaned[piece.cleaned])
            let findings = judge(from, to, rules)
            result.findings += findings.map(\.finding)
            if findings.isEmpty {
                result.text += to
            } else if let mended = mend(from, to, findings), judge(from, mended, rules).isEmpty {
                result.mended += 1
                result.text += mended
                keep(mended, to, findings)
            } else {
                result.restored += 1
                let heard = asHeard(from, like: to, isNewQuestion: findings.contains { $0.finding.reason == .question }, language: rules.language)
                result.text += heard
                keep(heard, to, findings)
            }
            if index + 1 < cuts.count { result.text += cleaned[piece.cleaned.upperBound..<cuts[index + 1].cleaned.lowerBound] }
        }
        return result
    }

    /// Joins the pieces an address or a command was cut into: in halves,
    /// neither of them would notice that it was changed.
    private static func whole(_ cuts: [Piece], _ protected: [String], _ said: String) -> [Piece] {
        var spans: [Range<String.Index>] = []
        for word in protected where !word.isEmpty {
            var from = said.startIndex
            while let range = said.range(of: word, range: from..<said.endIndex) {
                spans.append(range)
                from = range.upperBound
            }
        }
        guard !spans.isEmpty else { return cuts }
        return cuts.reduce(into: []) { result, piece in
            if let last = result.last, spans.contains(where: { $0.lowerBound < piece.said.lowerBound && $0.upperBound > piece.said.lowerBound }) {
                result[result.count - 1] = Piece(said: last.said.lowerBound..<piece.said.upperBound, cleaned: last.cleaned.lowerBound..<piece.cleaned.upperBound,
                    saidWords: last.saidWords.lowerBound..<piece.saidWords.upperBound, cleanedWords: last.cleanedWords.lowerBound..<piece.cleanedWords.upperBound)
            } else {
                result.append(piece)
            }
        }
    }

    private struct Rules {
        var spellings: [[String]]
        var protected: [String]
        var style: AppSettings.CleanupStyle
        var habits: [CleanupHabits.Change]
        var known: Knowledge
        /// Nil for English, and when it is not clear.
        var language: NLLanguage?
    }

    // MARK: Dress

    private static let counting = "one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty"
    private static let ordinals = "first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|last"
    private static let listWords = try! NSRegularExpression(
        pattern: "\\b(?:(?:\(ordinals))(?:ly)?|\(counting)|bullets?|lists?|listed|items?|steps?|points?|\\d{1,2})\\b", options: .caseInsensitive)
    private static let countedStart = try! NSRegularExpression(
        pattern: "^\\W*(?:(?:and|then|number|point|step|item) )*(?:(?:\(ordinals))(?:ly)?|\(counting)|\\d{1,2})[,.:]", options: .caseInsensitive)

    /// "Five, order tape.": one point of a list that is counted out loud.
    static func isCounted(_ sentence: String) -> Bool { countedStart.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)) != nil }

    /// Takes off what nobody dictated: headings, bold, bullets without a list
    /// in what was said, and em dashes.
    static func undressed(_ cleaned: String, said: String, allowsLists: Bool = false) -> String {
        var text = cleaned
        func replace(_ pattern: String, _ with: String) { text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        if !said.contains("\u{2014}") {
            replace("\\s*\u{2014}\\s*(?=[.,;:!?]|$)", "")
            replace("\\s*\u{2014}\\s*", ", ")
        }
        if !said.contains("\u{2013}") { replace("\\s+\u{2013}\\s+", ", ") }
        if !said.contains("#") { replace("(?m)^#{1,6} +", "") }
        if !said.contains("**") { replace("\\*\\*([^*\n]+)\\*\\*", "$1") }
        if !said.contains("`") { replace("`([^`\n]+)`", "$1") }
        replace("(?m)^[*\u{2022}] +", "- ")
        let isList = listWords.numberOfMatches(in: said, range: NSRange(said.startIndex..., in: said)) > 0
        if !isList, !allowsLists, !said.contains("\n- ") {
            replace("(?m)\n*^(?:- +|\\d{1,2}[.)] +)", " ")
            text = text.trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    /// "Kedi (a person's name)" is told to the model, "Kedi" is the spelling.
    static func plainTerm(_ line: String) -> String {
        guard let open = line.range(of: " (", options: .backwards), line.hasSuffix(")") else { return line }
        return String(line[..<open.lowerBound])
    }

    // MARK: As heard

    /// Takes out "um" and "uh" with their commas, and a word said twice in a
    /// row. Everything else stays as heard, numbers above all: "five five five".
    static func light(_ text: String) -> String {
        guard language(text) == nil else { return text }
        var text = text
        for (pattern, with) in [
            (#"(?i)(^|[.?!]\s+)(?:u[hm]+|uhm|erm|hmm)\b[,.]?\s*"#, "$1"),
            (#"(?i),?\s+(?:u[hm]+|uhm|erm|hmm)\b,?(?=\s|[.?!]|$)"#, ""),
        ] { text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        let words = SpokenWords.read(text)
        for (left, right) in zip(words, words.dropFirst()).reversed() where left.key == right.key && left.range.upperBound < right.range.lowerBound {
            guard left.kind != .number, left.kind != .half, !["had", "that", "very", "really", "no", "bye"].contains(left.key),
                !text[right.range].contains(where: \.isNumber), text[left.range].lowercased() == text[right.range].lowercased(),
                text[left.range.upperBound..<right.range.lowerBound].allSatisfy({ $0 == " " || $0 == "," }) else { continue }
            text.removeSubrange(left.range.upperBound..<right.range.upperBound)
        }
        return text
    }

    private static func asHeard(_ heard: String, like cleaned: String, isNewQuestion: Bool, language: NLLanguage?) -> String {
        guard language == nil else { return heard.trimmingCharacters(in: .whitespacesAndNewlines) }
        var text = light(heard).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = heard }
        if cleaned.first?.isLowercase == false, let first = text.first, first.isLowercase { text = first.uppercased() + text.dropFirst() }
        if let last = text.last, last.isLetter || last.isNumber, let end = cleaned.last, ".?!".contains(end) {
            let isQuestion = CleanupPieces.sentences(heard).last.map(isAsked) ?? false
            text += isQuestion ? "?" : end == "?" && isNewQuestion && !soundsLikeQuestion(heard) ? "." : String(end)
        }
        return text
    }

    /// The language when it is clearly not English. Short texts are taken for English.
    static func language(_ text: String) -> NLLanguage? {
        guard text.wordCount >= 3 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.dominantLanguage, best != .english, known.contains(best),
            let sure = recognizer.languageHypotheses(withMaximum: 2)[best], sure > 0.8 else { return nil }
        return best
    }

    /// Languages the speech model writes, with their words for "not".
    private static let known: Set<NLLanguage> = Set(nots.keys)
    private static let nots: [NLLanguage: Set<String>] = [
        .german: ["nicht", "kein", "keine", "keinen", "keinem", "keiner", "nie", "niemals", "nichts", "niemand", "ohne"],
        .french: ["pas", "jamais", "rien", "personne", "aucun", "aucune", "sans", "non"], .spanish: ["no", "nunca", "nada", "nadie", "sin", "jam\u{e1}s"],
        .italian: ["non", "mai", "niente", "nessuno", "senza", "no"], .portuguese: ["n\u{e3}o", "nunca", "nada", "sem"], .dutch: ["niet", "geen", "nooit", "niets", "zonder"],
        .swedish: ["inte", "aldrig", "ingen", "utan"], .danish: ["ikke", "aldrig", "ingen", "uden"], .norwegian: ["ikke", "aldri", "ingen", "uten"],
        .polish: ["nie", "nigdy", "bez"], .czech: ["ne", "nikdy", "bez"], .finnish: ["ei", "en", "et"], .hungarian: ["nem", "soha", "ne"], .romanian: ["nu", "f\u{103}r\u{103}"],
        .russian: ["\u{43d}\u{435}", "\u{43d}\u{435}\u{442}", "\u{431}\u{435}\u{437}"], .ukrainian: ["\u{43d}\u{435}", "\u{431}\u{435}\u{437}"],
        .greek: ["\u{3b4}\u{3b5}\u{3bd}", "\u{3bc}\u{3b7}\u{3bd}"], .bulgarian: ["\u{43d}\u{435}", "\u{431}\u{435}\u{437}"], .croatian: ["ne", "nije", "bez"], .slovak: ["nie", "bez"],
    ]

    // MARK: Pieces

    private struct Piece {
        var said: Range<String.Index>
        var cleaned: Range<String.Index>
        var saidWords: Range<Int>
        var cleanedWords: Range<Int>
    }

    /// Cuts both texts where a sentence of the result ends and the words on
    /// both sides of the cut stand next to each other in what was said too.
    private static func pieces(_ a: [SpokenWord], _ b: [SpokenWord], _ pairs: [(Int, Int)], said: String, cleaned: String) -> [Piece] {
        var result: [Piece] = []
        var (fromA, fromB) = (0, 0)
        var startA = said.startIndex, startB = cleaned.startIndex
        for (left, right) in zip(pairs, pairs.dropFirst()) where right.1 == left.1 + 1 && left.1 >= fromB {
            let between = cleaned[b[left.1].range.upperBound..<max(b[left.1].range.upperBound, b[right.1].range.lowerBound)]
            guard between.contains(where: { ".?!\n".contains($0) }), a[right.0].range.lowerBound >= a[left.0].range.upperBound else { continue }
            // What was dropped in between belongs to what follows, up to a sentence end in what was said.
            let gap = a[left.0 + 1..<right.0]
            let heard = said[a[left.0].range.upperBound..<a[right.0].range.lowerBound]
            if gap.contains(where: { $0.kind != .filler && $0.kind != .small }) && !heard.contains(where: { ".?!".contains($0) }) { continue }
            // A correction may reach back over the cut ("... at five. No, six.").
            if gap.contains(where: { cueWords.contains($0.key) || $0.kind == .negation }) { continue }
            let endB = end(of: b[left.1].range.upperBound, in: cleaned, before: b[right.1].range.lowerBound)
            let endA = end(of: a[left.0].range.upperBound, in: said, before: gap.first?.range.lowerBound ?? a[right.0].range.lowerBound)
            result.append(Piece(said: startA..<endA, cleaned: startB..<endB, saidWords: fromA..<left.0 + 1, cleanedWords: fromB..<right.1))
            (fromA, fromB) = (left.0 + 1, right.1)
            startA = skipSpace(endA, said)
            startB = skipSpace(endB, cleaned)
        }
        result.append(Piece(said: startA..<said.endIndex, cleaned: startB..<cleaned.endIndex, saidWords: fromA..<a.count, cleanedWords: fromB..<b.count))
        return result
    }

    private static func end(of index: String.Index, in text: String, before limit: String.Index) -> String.Index {
        var index = index
        while index < limit, !text[index].isWhitespace { index = text.index(after: index) }
        return index
    }

    private static func skipSpace(_ index: String.Index, _ text: String) -> String.Index {
        var index = index
        while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
        return index
    }

    // MARK: Judging one piece

    /// Where the two differ: words of what was said, and words of the result.
    private struct Place { var gone: Range<Int>, new: Range<Int> }
    private typealias Judged = (finding: Finding, place: Place?)

    private static let masked = try! NSRegularExpression(pattern: #"[A-Za-z]\*+|\*+[A-Za-z]"#)
    private static func masks(_ to: String, _ from: String) -> Bool {
        func count(_ text: String) -> Int { masked.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) }
        return count(to) > count(from)
    }

    private static let swearing = try! NSRegularExpression(
        pattern: #"^\w*(?:fuck|shit|bitch|asshole|arsehole|bastard|cunt|dickhead|piss|goddamn|bullshit|wank|bollock|twat|whore|slut|dumbass|jackass|badass)\w*$|^(?:damn|damned|dammit|crap|crappy|ass|arse|hell|dick|dicks|prick|pricks|bloody|cock|pussy|tits)$"#,
        options: .caseInsensitive)
    static func isSwearing(_ word: String) -> Bool { swearing.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) != nil }

    /// Words that set a limit or a condition. Those in one group stand for each other.
    private static let limits: [String: Int] = {
        let groups = [
            "around about roughly approximately circa", "almost nearly", "maybe perhaps possibly might", "probably likely", "only just", "except besides", "unless",
            "until", "if whether when", "before", "after once", "least minimum", "most maximum", "under below less", "over above more", "both", "every each all",
        ]
        var map: [String: Int] = [:]
        for (index, group) in groups.enumerated() { for word in group.split(separator: " ") { map[String(word)] = index } }
        return map
    }()

    private static func person(_ word: String) -> Int? {
        switch word {
        case "i", "me", "my", "mine", "myself": return 1
        case "you", "your", "yours": return 2
        case "he", "him", "his": return 3
        case "she", "her", "hers": return 4
        case "they", "them", "their", "theirs": return 5
        case "we", "us", "our", "ours": return 6
        default: return nil
        }
    }

    /// Small words that turn a sentence around when one takes the place of the other.
    private static let opposites: [(Set<String>, Set<String>)] = [
        (["less", "fewer"], ["more"]), (["all", "every", "each"], ["some", "any", "few"]), (["on"], ["off"]), (["up"], ["down"]), (["in", "into"], ["out"]),
        (["may", "might", "could"], ["will", "must", "shall"]), (["before"], ["after"]), (["always"], ["sometimes", "often"]), (["with"], ["without"]),
        (["to"], ["from"]), (["over", "above"], ["under", "below"]), (["should"], ["must"]), (["can"], ["must"]), (["and"], ["or"]), (["if", "when"], ["because", "since"]),
    ]

    /// Said out loud and written as a sign.
    private static let signs: [String: Character] = [
        "dash": "-", "hyphen": "-", "slash": "/", "dot": ".", "period": ".", "comma": ",", "colon": ":", "underscore": "_", "quote": "\"", "unquote": "\"", "bullet": "\n", "line": "\n", "paragraph": "\n",
    ]

    /// Words Rewrite may join sentences with although nobody said them.
    private static let joints: Set<String> = ["as", "regarding", "currently", "whether", "still"]
    /// And these only for another word that joins: "because" as "since".
    private static let reasons: Set<String> = ["since", "because", "so", "however", "although", "though", "but", "therefore", "and", "then", "as"]
    /// Small words that say something when nobody said them.
    private static let conditions: Set<String> = ["or", "if", "unless", "until", "because", "but", "except", "only", "while"]
    private static let subjects: Set<String> = ["i", "you", "he", "she", "it", "we", "they", "that", "this", "there", "these", "those", "nobody", "somebody", "everybody"]
    private static let verbs: Set<String> = [
        "is", "are", "was", "were", "am", "will", "would", "has", "have", "had", "can", "could", "do", "does", "did", "should", "might", "must", "may", "shall", "not", "goes", "go", "got",
        "looks", "works", "means", "needs", "takes", "comes", "makes", "gets",
    ]
    /// Content words that carry next to nothing: losing one is what cleanup is for.
    private static let airy: Set<String> = [
        "thing", "things", "stuff", "way", "bit", "lot", "think", "quite", "pretty", "simply", "totally", "obviously", "whatever", "something", "say", "said", "saying",
        "want", "wanted", "need", "try", "trying", "look", "please", "number", "point", "item", "step", "started", "start", "end",
    ]

    private static func judge(_ from: String, _ to: String, _ rules: Rules) -> [Judged] {
        var findings: [Judged] = []
        for word in rules.protected where from.contains(word) && !to.contains(word) { findings.append((Finding(reason: .protected, words: word), nil)) }
        if masks(to, from) { findings.append((Finding(reason: .swearing, words: ""), nil)) }
        if to.contains("?") && !from.contains("?") && rules.language == nil && !soundsLikeQuestion(from) || rules.language == nil && questions(to) < questions(from)
            || from.contains("?") && !to.contains("?") {
            findings.append((Finding(reason: .question, words: to), nil))
        }
        // A line that starts with a comma is what is left of something.
        let stray = { (text: String) in text.split(separator: "\n").filter { $0.first { $0 != " " }.map { ".,;:!?".contains($0) } == true }.count }
        if stray(to) > stray(from) { findings.append((Finding(reason: .order, words: "a line starts with a mark"), nil)) }
        if let language = rules.language, let words = nots[language] {
            func count(_ text: String) -> Int { text.lowercased().split { !$0.isLetter }.filter { words.contains(String($0)) }.count }
            if count(to) != count(from) { findings.append((Finding(reason: .negation, words: language.rawValue), nil)) }
        }

        let a = SpokenWords.read(from), b = SpokenWords.read(to)
        var places: [Place] = []
        var (i, j) = (0, 0)
        for (x, y) in SpokenWords.aligned(a, b) + [(a.count, b.count)] {
            if i < x || j < y { places.append(Place(gone: i..<x, new: j..<y)) }
            (i, j) = (x + 1, y + 1)
        }

        // First what each place explains by itself, then what only moved.
        var lost: [[Int]] = [], added: [[Int]] = []
        for place in places {
            let (l, n) = settled(a, place.gone, b, place.new, rules)
            lost.append(l)
            added.append(n)
        }
        var moved: Set<Int> = []
        for place in places.indices {
            added[place].removeAll { index in
                for other in places.indices {
                    guard let at = lost[other].firstIndex(where: { a[$0].kind == b[index].kind && (a[$0].key == b[index].key || b[index].kind == .content && isSame(a[$0], b[index], rules)) })
                    else { continue }
                    if other != place { moved.insert(lost[other][at]) }
                    lost[other].remove(at: at)
                    return true
                }
                return false
            }
        }
        let numbersKept = digits(a, places.map(\.gone), lost) == digits(b, places.map(\.new), added)
        for (index, place) in places.enumerated() {
            let context = Context(a: a, b: b, said: from, written: to, place: place, rules: rules, sameNumbers: numbersKept)
            findings += weigh(context, lost: lost[index], added: added[index]).map { ($0, place) }
        }

        // Anna told Ben is not Ben told Anna.
        if rules.style == .tidy {
            // The first word of a sentence shows only on the other side whether it is a name.
            let names = Set((a + b).filter(\.isName).map(\.key))
            let (said, wrote) = (a.map(\.key).filter(names.contains), b.map(\.key).filter(names.contains))
            let order = said.filter { name in said.filter { $0 == name }.count == 1 && wrote.filter { $0 == name }.count == 1 }
            let kept = wrote.filter(order.contains)
            if kept != order { findings.append((Finding(reason: .order, words: kept.joined(separator: " ")), nil)) }
        }
        // "340, not three fifty" is not "350, not 340": the same digits in another order.
        let row = { (words: [SpokenWord]) in words.filter { $0.kind == .number }.map(\.key).joined().filter(\.isNumber) }
        if row(a) != row(b), row(a).sorted() == row(b).sorted() { findings.append((Finding(reason: .order, words: row(b)), nil)) }
        findings += joined(a, b, from, to).map { ($0, nil) }
        // Tidy keeps the order: words that went elsewhere make something else the subject.
        let movedWords = places.indices.reduce(0) { sum, index in
            sum + places[index].gone.filter { a[$0].kind == .content && !lost[index].contains($0) && moved.contains($0) }.count
        }
        if rules.style == .tidy, movedWords >= 2 { findings.append((Finding(reason: .order, words: "\(movedWords) moved"), nil)) }
        // Little is left, and nobody took anything back.
        func length(_ words: [SpokenWord]) -> Int { words.filter { $0.kind != .filler && $0.kind != .number }.count }
        let (spoken, left) = (length(a), length(b))
        if spoken >= 8, Double(left) < Double(spoken) * (rules.style == .rewrite ? 0.3 : 0.4), !a.indices.contains(where: { cue(a, $0, b, said: from) > 0 }) {
            findings.append((Finding(reason: .passage, words: "\(left) of \(spoken)"), nil))
        }
        return findings
    }

    /// "I do not remember, that is the second key": without the comma the first
    /// statement is about the second.
    private static func joined(_ a: [SpokenWord], _ b: [SpokenWord], _ from: String, _ to: String) -> [Finding] {
        let pairs = SpokenWords.aligned(a, b)
        var findings: [Finding] = []
        for (left, right) in zip(pairs, pairs.dropFirst()) where right.1 == left.1 + 1 {
            // "at nine at ten" is not 9:10: numbers with a word between them do not make one.
            if a[left.0].kind == .number, a[right.0].kind == .number, right.0 > left.0 + 1, b[left.1].range.upperBound < b[right.1].range.lowerBound,
                to[b[left.1].range.upperBound..<b[right.1].range.lowerBound].allSatisfy({ !$0.isWhitespace }), !["dot", "colon", "dash", "slash"].contains(a[left.0 + 1].key) {
                findings.append(Finding(reason: .number, words: a[left.0].key + " " + a[right.0].key))
            }
            guard a[(left.0 + 1)..<right.0].allSatisfy({ $0.kind == .filler }), subjects.contains(a[right.0].key) else { continue }
            func mark(_ text: String, _ x: SpokenWord, _ y: SpokenWord) -> Bool {
                y.range.lowerBound > x.range.upperBound && text[x.range.upperBound..<y.range.lowerBound].contains { ",;:.!?\n()\u{2014}\u{2013}".contains($0) }
            }
            guard mark(from, a[left.0], a[right.0]), !mark(to, b[left.1], b[right.1]) else { continue }
            // "and, I think" and "so, we" lose their comma every day.
            if ["and", "but", "so", "or", "because", "if", "when", "that", "which", "then", "well", "ok", "yes", "no", "now", "also", "though", "while", "as", "than", "like", "say", "said"].contains(a[left.0].key) { continue }
            // A pronoun, or "that is".
            let isStatement = person(a[right.0].key) != nil || a[right.0].key == "it" || right.0 + 1 < a.count && verbs.contains(a[right.0 + 1].key)
            var start = left.0
            while start > 0, !mark(from, a[start - 1], a[start]) { start -= 1 }
            let before = a[start...left.0]
            guard isStatement, before.contains(where: { verbs.contains($0.key) || person($0.key) != nil || subjects.contains($0.key) }) else { continue }
            findings.append(Finding(reason: .joined, words: "\(a[left.0].key) \(a[right.0].key)"))
        }
        return findings
    }

    private static func digits(_ words: [SpokenWord], _ places: [Range<Int>], _ open: [[Int]]) -> String {
        open.joined().filter { words[$0].kind == .number }.map { words[$0].key }.joined().filter { $0.isNumber || $0 == "-" }
    }

    /// What of a place is still open after spellings, habits and other forms of
    /// the same word: places in `a` that are lost, places in `b` that are new.
    private static func settled(_ a: [SpokenWord], _ gone: Range<Int>, _ b: [SpokenWord], _ new: Range<Int>, _ rules: Rules) -> ([Int], [Int]) {
        var lost = Array(gone), added = Array(new)
        guard !lost.isEmpty, !added.isEmpty else { return (lost, added) }
        // The same letters, cut differently: "fetch user" and "fetchuser".
        if lost.map({ a[$0].key }).joined() == added.map({ b[$0].key }).joined() { return ([], []) }
        // The owner corrected exactly this before.
        for habit in rules.habits {
            guard let i = lost.map({ a[$0].key }).firstRange(of: habit.lost), let j = added.map({ b[$0].key }).firstRange(of: habit.added) else { continue }
            lost.removeSubrange(i)
            added.removeSubrange(j)
        }
        let (l, n) = withoutTerms(lost.map { a[$0] }, added.map { b[$0] }, rules)
        lost = lost.filter { index in l.contains { $0.range == a[index].range && $0.key == a[index].key } }
        added = added.filter { index in n.contains { $0.range == b[index].range && $0.key == b[index].key } }
        added.removeAll { index in
            guard b[index].kind == .content || b[index].kind == .small,
                let at = lost.firstIndex(where: { (a[$0].kind == .content || a[$0].kind == .small) && isSame(a[$0], b[index], rules) }) else { return false }
            lost.remove(at: at)
            return true
        }
        return (lost, added)
    }

    private struct Context {
        let a: [SpokenWord], b: [SpokenWord]
        let said: String, written: String
        let place: Place
        let rules: Rules
        /// The open numbers of the whole piece have the same digits: "seven thirty" and "7:30".
        let sameNumbers: Bool
    }

    private static func weigh(_ c: Context, lost: [Int], added: [Int]) -> [Finding] {
        let (a, b, gone, new) = (c.a, c.b, c.place.gone, c.place.new)
        var findings: [Finding] = []
        func find(_ reason: Reason, _ words: String) { findings.append(Finding(reason: reason, words: words)) }
        let near = a[max(0, gone.lowerBound - 4)..<min(a.count, gone.upperBound + 4)].map(\.key)
        let hasDay = a.contains { ["morning", "afternoon", "evening", "night", "tonight", "noon", "midnight", "@am", "@pm"].contains($0.key) }

        for index in added {
            let word = b[index]
            switch word.kind {
            case .filler: continue
            case .small:
                // "a folder, a label" as "a folder or a label", or an "if" from nowhere.
                guard conditions.contains(word.key) else { continue }
                let was = Set(gone.map { a[$0].key })
                let stands = word.key == "if" ? ["whether", "when"] : reasons.contains(word.key) ? Array(reasons) : word.key == "only" ? ["just"] : word.key == "while" ? ["and", "when", "as"] : []
                if was.isDisjoint(with: stands) { find(.added, word.key) }
            case .number:
                if c.sameNumbers || isListNumber(b, index, c.written) && !lost.contains(where: { a[$0].kind == .number }) { continue }
                find(.number, word.key)
            case .half:
                let part = word.key == "@am" ? ["morning"] : ["afternoon", "evening", "night", "tonight"]
                if !a.contains(where: { part.contains($0.key) }) { find(.number, word.key) }
            case .negation:
                if !lost.contains(where: { a[$0].kind == .negation }) { find(.negation, "+" + word.key) }
            case .content:
                // "fetchuser" beside "fetch" and "user"
                if word.key.count >= 5, near.joined().contains(word.key) { continue }
                if c.rules.style == .rewrite, joints.contains(word.key) || reasons.contains(word.key) && gone.contains(where: { reasons.contains(a[$0].key) }) { continue }
                // Said elsewhere: "run a, then b" as "run a, then run b". More than that is a sentence written twice.
                if !word.isName, a.contains(where: { $0.key == word.key }), added.filter({ b[$0].kind == .content }).count < 3, !added.contains(where: { leading.contains(b[$0].key) }) { continue }
                find(word.isName ? .name : .added, word.key)
            }
        }

        // "the design team the marketing team": an "and" nobody said makes both of what was one instead of the other.
        if new.contains(where: { ["and", "or"].contains(b[$0].key) }), !gone.contains(where: { ["and", "or"].contains(a[$0].key) }),
            gone.upperBound > 0, gone.upperBound < a.count, !between(a, gone.upperBound, c.said).contains(where: { !$0.isWhitespace }), !between(a, gone.lowerBound, c.said).contains(where: { !$0.isWhitespace }),
            a[max(0, gone.lowerBound - 3)..<gone.lowerBound].contains(where: { $0.key == a[gone.upperBound].key }) {
            find(.added, "and")
        }

        for (one, other) in opposites {
            let (l, n) = (Set(gone.map { a[$0].key }), Set(new.map { b[$0].key }))
            for (x, y) in [(one, other), (other, one)] where !l.isDisjoint(with: x) && !n.isDisjoint(with: y) && l.isDisjoint(with: y) && n.isDisjoint(with: x) {
                find(.limit, l.intersection(x).joined() + " " + n.intersection(y).joined())
            }
        }

        // "had better" and "I'd better" are the same.
        let isHad = gone.contains { a[$0].key == "had" } || new.contains { b[$0].key == "had" }
        let isAble = gone.contains { a[$0].key == "able" } || new.contains { b[$0].key == "able" }
        func force(_ word: SpokenWord) -> Int? { word.key == "would" && isHad || word.key == "can" && isAble ? nil : forces[word.key] }
        let (forcesGone, forcesNew) = (lost.filter { force(a[$0]) != nil }, added.filter { force(b[$0]) != nil })

        let open = lost.filter { a[$0].kind != .filler }
        guard !open.isEmpty else {
            // "we ship on Friday" as "we will ship on Friday".
            for index in forcesNew where !isTense(b[index].key) { find(.force, "+" + b[index].key) }
            return findings
        }
        if keepsFirst(a, gone, said: c.said) {
            find(.correction, open.map { a[$0].key }.joined(separator: " "))
            return findings
        }
        switch correction(a, gone, b, said: c.said) {
        case .right: return findings
        case .wrongWay:
            find(.correction, open.map { a[$0].key }.joined(separator: " "))
            return findings
        case .none: break
        }
        if isRestarted(a, gone, said: c.said) { return findings }

        if let index = forcesNew.first(where: { new in !isTense(b[new].key) || forcesGone.contains { isTense(a[$0].key) } }),
            !forcesGone.contains(where: { force(a[$0]) == force(b[index]) }) {
            find(.force, forcesGone.map { a[$0].key }.joined(separator: " ") + " " + b[index].key)
        } else if let index = forcesGone.first(where: { index in
            if isBrokenOff(a, index, lost, said: c.said) || isShortened(a[index], before: new.lowerBound, b, c.written) { return false }
            // Gone together with its verb ("I would say") it is a phrase that went.
            return index + 1 < a.count && !lost.contains(index + 1) && !forcesNew.contains { force(b[$0]) == force(a[index]) }
                && (!isTense(a[index].key) || new.isEmpty && index > 0 && !lost.contains(index - 1))
        }) {
            find(.force, "-" + a[index].key)
        }

        // "Second, coffee filters" as a line of its own: the line does the counting.
        let start = new.lowerBound > 0 ? b[new.lowerBound - 1].range.upperBound : c.written.startIndex
        let end = new.upperBound < b.count ? b[new.upperBound].range.lowerBound : c.written.endIndex
        let isLine = (start < end && c.written[start..<end].contains("\n")) || new.contains { isListNumber(b, $0, c.written) }
        let limitsLeft = Set(b[max(0, new.lowerBound - 6)..<min(b.count, new.upperBound + 6)].compactMap { limits[$0.key] })
        var facts: [String] = []
        for index in open {
            let word = a[index]
            if let group = limits[word.key], !limitsLeft.contains(group), !["when", "just", "all", "might", "likely", "once", "both", "every", "each", "most", "least"].contains(word.key),
                !["about", "over", "around", "more", "less", "after"].contains(word.key) || index + 1 < a.count && a[index + 1].kind == .number {
                find(.limit, "-" + word.key)
                continue
            }
            switch word.kind {
            case .number:
                if c.sameNumbers { continue }
                if isLine, let value = Int(word.key), value <= 20, !c.said[word.range].contains(where: \.isNumber), !added.contains(where: { b[$0].kind == .number }) { continue }
                // "one" is as often a pronoun as a number.
                if word.key == "1", !added.contains(where: { b[$0].kind == .number }), c.said[word.range].lowercased() == "one" { continue }
                find(.number, "-" + word.key)
            case .half: if !b.contains(where: { $0.key == word.key }) { find(.number, "-" + word.key) }
            case .negation: if !added.contains(where: { b[$0].kind == .negation }) && !isSaidAgain(a, gone, said: c.said) { find(.negation, "-" + word.key) }
            case .content:
                if isSwearing(word.key) { find(.swearing, "-" + word.key) }
                else if word.isName { find(.name, "-" + word.key) }
                else if hasDay, word.key == "morning", b.contains(where: { $0.key == "@am" }) { continue }
                else if ["afternoon", "evening", "night"].contains(word.key), b.contains(where: { $0.key == "@pm" }) { continue }
                else if let sign = signs[word.key], c.written.filter({ $0 == sign }).count > c.said.filter({ $0 == sign }).count { continue }
                else if isLine, ["number", "point", "item", "step", "bullet", "list", "new"].contains(word.key) { continue }
                else if !airy.contains(word.key) || c.rules.style == .tidy && open.count >= 4 { facts.append(word.key) }
            case .small, .filler: continue
            }
        }
        let (was, now) = (Set(gone.compactMap { person(a[$0].key) }), Set(new.compactMap { person(b[$0].key) }))
        if !was.isEmpty, !now.isEmpty, was.isDisjoint(with: now) { find(.person, open.map { a[$0].key }.joined(separator: " ")) }

        // Rewrite may shorten a phrase, not leave out who, what, when or how much.
        if c.rules.style == .rewrite, !facts.isEmpty, facts.count <= 2 {
            let telling = tellingWords(c.said)
            let breaks: Set<String> = ["line", "paragraph"]
            let missing = open.filter { index in
                guard a[index].kind == .content, facts.contains(a[index].key), telling.contains(a[index].range.lowerBound) else { return false }
                // Said three times and written once is not left out.
                return !b.contains { SpokenWords.isSame($0.key, a[index].key) } && !breaks.contains(a[index].key) && !(index + 1 < a.count && a[index].key == "new" && breaks.contains(a[index + 1].key))
            }
            if !missing.isEmpty { find(.lost, missing.map { a[$0].key }.joined(separator: " ")) }
        }

        if open.count >= 20 || dropsSentence(a, gone, open: open, said: c.said) {
            find(.passage, "\(open.count) words")
        } else if facts.count > (c.rules.style == .rewrite && !isSecond(a, gone) ? 2 : 0) {
            find(.lost, facts.joined(separator: " "))
        }
        return findings
    }

    // MARK: Should, can, will, was

    private static let forces: [String: Int] = [
        "should": 0, "can": 1, "could": 2, "will": 3, "would": 4, "must": 5, "may": 6, "might": 6, "shall": 7, "is": 8, "are": 8, "am": 8, "was": 9, "were": 9,
    ]
    private static func isTense(_ word: String) -> Bool { (forces[word] ?? 0) >= 8 }

    /// "I can, let me", "We should I think we", "is was", "can could": begun and
    /// not finished, and what was said after it is all there. "You must, however" is not:
    /// its "you" is still waiting for the verb.
    private static func isBrokenOff(_ a: [SpokenWord], _ index: Int, _ lost: [Int], said: String) -> Bool {
        guard index + 1 < a.count else { return false }
        if forces[a[index + 1].key] != nil, a[index + 1].key != a[index].key, isTense(a[index].key) == isTense(a[index + 1].key) { return true }
        guard index > 0, lost.contains(index - 1) else { return false }
        if subjects.contains(a[index + 1].key) { return true }
        // "When you can, send it" and "We should, if possible, ship it" are finished.
        if index > 1 && ["when", "where", "as", "while", "what", "that"].contains(a[index - 2].key) || ["if", "when", "though", "however", "hopefully", "ideally"].contains(a[index + 1].key) { return false }
        return between(a, index + 1, said).contains(",")
    }

    /// "The server is down" as "The server's down": the "is" is in the word before.
    private static func isShortened(_ word: SpokenWord, before place: Int, _ b: [SpokenWord], _ written: String) -> Bool {
        guard word.key == "is", place > 0 else { return false }
        let last = written[b[place - 1].range]
        return last.hasSuffix("'s") || last.hasSuffix("\u{2019}s")
    }

    /// Hedges and phrases that carry nothing, although they are nouns or adjectives.
    private static let loose: Set<String> = [
        "whole", "actual", "exact", "certain", "sure", "case", "fact", "moment", "matter", "idea", "sense", "good", "nice", "able", "little", "word", "words", "place", "kind", "sort", "guess",
    ]
    private static let times: Set<String> = ["today", "tomorrow", "yesterday", "tonight", "soon", "later", "early", "late", "immediately", "daily", "weekly", "monthly", "yearly", "twice", "half"]

    /// Where the words stand that say who, what, when and how much.
    private static func tellingWords(_ text: String) -> Set<String.Index> {
        let words = NotesGrammar.words(text)
        return Set(words.indices.filter { index in
            let word = words[index]
            guard !loose.contains(word.text) else { return false }
            // "the signed contract": a verb that says which one.
            if word.isVerb, word.isPast, index > 0, index + 1 < words.count, words[index + 1].kind == .noun, words[index - 1].kind == .determiner { return true }
            return times.contains(word.text) || [.noun, .adjective, .number, .personalName, .placeName, .organizationName].contains(word.kind)
        }.map { words[$0].range.lowerBound })
    }

    /// "on the left on the right": what is gone began like what stands before it, and counts more.
    private static func isSecond(_ a: [SpokenWord], _ gone: Range<Int>) -> Bool {
        gone.lowerBound > 0 && a[max(0, gone.lowerBound - gone.count - 1)..<gone.lowerBound].contains { $0.key == a[gone.lowerBound].key }
    }

    /// "4. " at the start of a line.
    private static func isListNumber(_ b: [SpokenWord], _ index: Int, _ text: String) -> Bool {
        let range = b[index].range
        guard b[index].kind == .number, b[index].key.count <= 2, range.upperBound < text.endIndex, ".)".contains(text[range.upperBound]) else { return false }
        return text[..<range.lowerBound].last { $0 != " " && $0 != "\t" }.map { $0 == "\n" } ?? true
    }

    /// "because nobody, there's no stopper": broken off at a comma and said
    /// again with another word for no.
    private static func isSaidAgain(_ a: [SpokenWord], _ gone: Range<Int>, said: String) -> Bool {
        guard gone.count <= 3, gone.upperBound < a.count else { return false }
        return between(a, gone.upperBound, said).contains(",") && a[gone.upperBound..<min(a.count, gone.upperBound + 4)].contains { $0.kind == .negation }
    }

    /// A whole sentence with something in it is gone: "Make this shorter."
    private static func dropsSentence(_ a: [SpokenWord], _ gone: Range<Int>, open: [Int], said: String) -> Bool {
        var content = 0
        var isWhole = gone.lowerBound == 0 || endsSentence(a, gone.lowerBound - 1, said)
        for index in gone {
            if open.contains(index), a[index].kind != .small, a[index].kind != .filler { content += 1 }
            guard endsSentence(a, index, said) else { continue }
            if isWhole, content >= 1, !(content == 1 && a.count < 4) { return true }
            (isWhole, content) = (true, 0)
        }
        return false
    }

    private static func endsSentence(_ a: [SpokenWord], _ index: Int, _ said: String) -> Bool {
        let end = a[index].range.upperBound
        let next = index + 1 < a.count ? a[index + 1].range.lowerBound : said.endIndex
        return next > end && said[end..<next].contains { ".?!\n".contains($0) }
    }

    /// What stands in front of a word: spaces, a comma, a full stop.
    private static func between(_ a: [SpokenWord], _ index: Int, _ said: String) -> Substring {
        guard index > 0, index < a.count, a[index].range.lowerBound > a[index - 1].range.upperBound else { return "" }
        return said[a[index - 1].range.upperBound..<a[index].range.lowerBound]
    }

    // MARK: Taken back

    private enum Correction { case none, right, wrongWay }

    /// How many words a "no wait" at this place has, or none. A word that is
    /// still in the result took nothing back, and "wait for me", "sorry about
    /// that" and "instead of" never do.
    private static func cue(_ a: [SpokenWord], _ index: Int, _ b: [SpokenWord], said: String) -> Int {
        let word = a[index]
        let next = index + 1 < a.count ? a[index + 1] : nil, before = index > 0 ? a[index - 1].key : ""
        // "sorry for the noise", but "for four, sorry, for six"
        let isPaused = between(a, index + 1, said).contains(",")
        func isGone(_ key: String) -> Bool { b.filter { $0.key == key }.count < a.filter { $0.key == key }.count }
        switch word.key {
        // "never mind" inside a sentence; as a sentence of its own it may just mean what it says.
        case "never": return next?.key == "mind" && isGone("mind") && !between(a, index, said).contains(where: { ".?!\n".contains($0) }) && index > 0 ? 2 : 0
        case "make": return next?.key == "that" && isGone("make") ? 2 : 0
        case "scratch", "strike": return next?.key == "that" && isGone(word.key) ? 2 : 0
        case "meant": return before == "i" && isGone("meant") ? 1 : 0
        case "mean": return before == "i" && isGone("mean") && !(index > 1 && a[index - 2].key == "what") ? 1 : 0
        case "wait":
            if let next, !isPaused, next.kind == .number || ["for", "until", "till", "a", "to", "here", "there"].contains(next.key) { return 0 }
            return isGone("wait") ? 1 : 0
        case "sorry":
            if let next, !isPaused, ["for", "about", "that", "to", "if", "but", "i"].contains(next.key) { return 0 }
            // "oh no I'm sorry, the other one"
            if before == "am", index > 2, a[index - 3].key == "no" { return isGone("sorry") ? 1 : 0 }
            if ["am", "are", "so", "very", "is", "was", "be", "say"].contains(before) { return 0 }
            return isGone("sorry") ? 1 : 0
        case "rather":
            let isApart = before == "or" || index > 0 && a[index - 1].kind == .filler || between(a, index, said).contains(",")
            return isApart && next?.key != "than" && isGone("rather") ? 1 : 0
        case "actually": return isGone("actually") && (before == "or" || before == "no" || next?.key == "no" || next?.key == "make") ? 1 : 0
        case "correction", "oops": return isGone(word.key) ? 1 : 0
        // A "no" that stands alone, or after what it takes back.
        case "no":
            guard isGone("no") else { return 0 }
            if isApart(word, said) { return 1 }
            // "no sorry", "no wait", and "the British no the French"
            if let next, ["sorry", "wait", "no", "rather", "actually"].contains(next.key) { return 1 }
            let left = a[..<index].last { $0.kind != .small && $0.kind != .filler }, right = a[(index + 1)...].first { $0.kind != .small && $0.kind != .filler }
            return left != nil && right != nil && (left!.isName && right!.isName || left!.kind == .number && right!.kind == .number) ? 1 : 0
        // "Oskar or uh Ines"
        case "or": return next?.kind == .filler && isGone("or") ? 2 : 0
        default: return 0
        }
    }

    /// "Thursday, no wait, Friday": the words that take something back stand in
    /// what is gone. When what came after them is gone, the wrong half was kept.
    private static func correction(_ a: [SpokenWord], _ gone: Range<Int>, _ b: [SpokenWord], said: String) -> Correction {
        var found: Range<Int>?
        for index in max(0, gone.lowerBound - 1)..<min(a.count, gone.upperBound + 2) {
            var length = cue(a, index, b, said: said)
            // "the number no percentage": without punctuation, "no" behind what it takes back.
            if length == 0, a[index].key == "no", gone.contains(index), index > gone.lowerBound, index + 1 == gone.upperBound,
                !a[gone.lowerBound..<index].contains(where: { ["and", "or", "but"].contains($0.key) }),
                a[gone.lowerBound..<index].contains(where: { $0.kind == .content || $0.kind == .number }) { length = 1 }
            if length > 0 { found = (found?.lowerBound ?? index)..<index + length }
        }
        guard var found else { return .none }
        // The other words of a correction: "actually no", "hmm, no, scratch that".
        let helpers: Set<String> = ["no", "wait", "sorry", "actually", "rather", "i", "am", "mean", "meant", "or", "ok", "oh", "well"]
        func isHelper(_ index: Int) -> Bool { a[index].kind == .filler || helpers.contains(a[index].key) }
        while found.upperBound < gone.upperBound, isHelper(found.upperBound), !["i", "am"].contains(a[found.upperBound].key) { found = found.lowerBound..<found.upperBound + 1 }
        while found.lowerBound > gone.lowerBound, isHelper(found.lowerBound - 1) { found = found.lowerBound - 1..<found.upperBound }
        // One attempt is taken back, not the sentences before it, and only when what follows takes its place.
        let ahead = gone.lowerBound..<max(gone.lowerBound, min(found.lowerBound, gone.upperBound))
        if ahead.dropLast().contains(where: { endsSentence(a, $0, said) }) || !isReplaced(a, ahead, from: max(found.upperBound, gone.upperBound), said: said) { return .none }
        let tells: (SpokenWord) -> Bool = { [.content, .number, .negation, .half].contains($0.kind) || person($0.key) != nil }
        let behind = a[min(found.upperBound, gone.upperBound)..<gone.upperBound].filter(tells)
        // The same words may have stayed on either side ("we should cut, no, we should limit").
        let kept = (a[max(0, gone.lowerBound - 8)..<gone.lowerBound] + a[gone.upperBound..<min(a.count, gone.upperBound + 8)]).map(\.key)
        if behind.contains(where: { !kept.contains($0.key) }) { return .wrongWay }
        return .right
    }

    /// "Monday, no wait, Tuesday": what stays is of the same kind as what goes,
    /// or begins the same way ("send it to Dana, no, send it to Ben"). A
    /// statement of its own is never replaced by the next one, whatever word
    /// stands between them: "Never deploy on Friday, sorry, ask Marta."
    private static func isReplaced(_ a: [SpokenWord], _ taken: Range<Int>, from next: Int, said: String) -> Bool {
        let old = taken.filter { a[$0].kind != .filler }
        guard let first = old.first else { return true }
        let new = Array(a.indices[min(next, a.count)...].filter { a[$0].kind != .filler }.prefix(old.count + 3))
        guard let begin = new.first else { return false }
        // A "not" only gives way to another one.
        if old.contains(where: { a[$0].kind == .negation }), !new.contains(where: { a[$0].kind == .negation }) { return false }
        let tells: (Int) -> Bool = { a[$0].kind == .number || a[$0].isName || a[$0].kind == .content }
        // The same beginning, word for word or with a word of its own in common.
        if a[first].key == a[begin].key || !Set(old.filter(tells).map { a[$0].key }).isDisjoint(with: new.map { a[$0].key }) { return true }
        // In the middle of a sentence: a number for a number, a name for a name, a thing for a thing.
        let isWhole = first == 0 || endsSentence(a, first - 1, said) || between(a, first, said).contains { ",;:".contains($0) }
        guard let was = old.last(where: tells), let now = new.first(where: tells) else { return !old.contains(where: tells) }
        // "let's say, five thousand, no, ten thousand"
        let isAlone = old.filter(tells).count == 1
        if a[was].kind == .number || a[now].kind == .number { return a[was].kind == a[now].kind && (isAlone || !isWhole) }
        if isAlone, a[was].isName, a[now].isName { return true }
        return !isWhole && old.filter(tells).count <= 3
    }

    private static func isApart(_ word: SpokenWord, _ text: String) -> Bool {
        let after = text[word.range.upperBound...].first ?? "."
        let before = text[..<word.range.lowerBound].last { !$0.isWhitespace } ?? "."
        let next = text[word.range.upperBound...].drop { !$0.isLetter }.prefix { $0.isLetter }.lowercased()
        return (",.!".contains(after) || next == "wait" || next == "sorry") && ",.!?".contains(before)
    }

    // MARK: Two versions that end alike

    /// Words that begin a phrase and decide what it says.
    private static let placing: Set<String> = Set("""
        in on at by to from with without into onto out over under above below behind beside besides between near next inside outside before after until since during
        for of off up down across through along around against toward towards about past beyond front instead if when unless while
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let leading: Set<String> = placing.union("""
        this that these those my your his her our their its should can could will would must may might shall is are was were
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let pointing: Set<String> = ["it", "him", "her", "them", "me", "you", "us", "that", "this", "these", "those", "there", "here"]

    /// "Behind the house in front of the house" as "behind the house": both
    /// versions end alike, and the one that stayed is the first. The beginning
    /// of the second is what is gone.
    private static func keepsFirst(_ a: [SpokenWord], _ place: Range<Int>, said: String) -> Bool {
        var gone = place
        while gone.lowerBound > 0, !gone.isEmpty, a[gone.lowerBound - 1].key == a[gone.upperBound - 1].key { gone = gone.lowerBound - 1..<gone.upperBound - 1 }
        let inside = gone.filter { a[$0].kind != .filler }
        guard inside.count >= 2, let last = inside.last, let before = a.indices[..<gone.lowerBound].last(where: { a[$0].kind != .filler }), !endsSentence(a, before, said) else { return false }
        let after = Array(a.indices[gone.upperBound...].filter { a[$0].kind != .filler }.prefix(inside.count + 1))
        let shared = zip(inside, after).prefix { a[$0].key == a[$1].key }.count
        // The end both have. The same words again and nothing else is only said twice.
        guard shared > 0, shared < inside.count else { return false }
        // "Above the, below the header", "it will be, it should be": one place or one verb for the other, whatever they share.
        let (l, r) = (a[before].key, a[last].key)
        if l != r, placing.contains(l) && placing.contains(r) || forces[l] != nil && forces[r] != nil && !isTense(l) && !isTense(r) { return true }
        // "at my, at our house" begin alike: the "at" both have is no end of anything. "Above it below it" is one.
        let isEnd = inside[..<shared].contains { a[$0].kind == .content && !leading.contains(a[$0].key) || a[$0].kind == .number }
            || pointing.contains(a[inside[shared - 1]].key) && (after.count == shared || between(a, after[shared], said).contains { ",;:.?!\n".contains($0) })
        if isEnd, leading.contains(a[before].key), leading.contains(a[last].key) { return true }
        // "Upstairs in the box downstairs in the box": nothing stands where "downstairs" stood.
        let rest = inside[shared...].filter { a[$0].kind == .content || a[$0].kind == .number }
        guard a[before].kind == .content, a[inside[0]].kind == .small, inside[..<shared].contains(where: { a[$0].kind == .content }), !rest.isEmpty else { return false }
        guard after.count > shared else { return true }
        return between(a, after[shared], said).contains { ",;:.?!\n".contains($0) }
    }

    // MARK: Said again

    /// "at nine at ten", "we need we need": the speaker broke off and began the
    /// same part again. A finished sentence is no false start, nor is one of
    /// two things joined by "and" or "or", nor an order with its own words
    /// behind a comma ("call Anna, call Ben").
    private static func isRestarted(_ a: [SpokenWord], _ place: Range<Int>, said: String) -> Bool {
        // "in the [kitchen in the] hall" is "[in the kitchen] in the hall".
        var gone = place
        while gone.lowerBound > 0, !gone.isEmpty, a[gone.lowerBound - 1].key == a[gone.upperBound - 1].key { gone = gone.lowerBound - 1..<gone.upperBound - 1 }
        let spoken = gone.filter { a[$0].kind != .filler }
        guard let first = spoken.first, let last = spoken.last, spoken.count <= 10, gone.upperBound < a.count || gone.lowerBound > 0 else { return false }
        if gone.contains(where: { endsSentence(a, $0, said) }) { return false }
        let joins: Set<String> = ["and", "or", "but", "nor"]
        let after = a[gone.upperBound..<min(a.count, gone.upperBound + spoken.count + 2)]
        let before = a[max(0, gone.lowerBound - spoken.count)..<gone.lowerBound]
        // The same words, letter for letter, beside each other.
        let run = spoken.map { a[$0].key }
        if after.filter({ $0.kind != .filler }).prefix(run.count).map(\.key) == run || before.filter({ $0.kind != .filler }).suffix(run.count).map(\.key) == run {
            // "don't not" is not a slip, "not, not" is.
            if spoken.allSatisfy({ a[$0].kind == .number }) { return false }
            if run.count == 1, a[first].kind == .negation,
                [gone.lowerBound - 1, gone.upperBound].contains(where: { a.indices.contains($0) && a[$0].key == run[0] && said[a[$0].range].lowercased() != said[a[first].range].lowercased() }) { return false }
            return true
        }
        guard let next = after.first, !joins.contains(a[last].key), !joins.contains(next.key), !joins.contains(a[first].key) || !after.contains(where: { $0.kind == .content && !run.contains($0.key) }) else { return false }
        if spoken.contains(where: { joins.contains(a[$0].key) && $0 != first }) { return false }

        // "the small pot, the blue pot" is not "the small blue pot": what is gone begins in the middle of a thing whose first half stayed.
        // "Above the list" begins with a word that places it, not with a thing.
        let begins = leading.contains(a[first].key) && !gone.contains { a[$0].kind == .negation }
        if a[first].kind == .content, !begins, let left = before.last, left.kind == .content || left.kind == .number, next.kind == .content, next.key != a[first].key, between(a, first, said).allSatisfy(\.isWhitespace) { return false }
        // It has to come back to a telling word it had, or begin or end the same way right beside it.
        let again = Set(after.map(\.key))
        let telling = Set(spoken.filter { a[$0].kind != .small }.map { a[$0].key })
        guard !telling.isDisjoint(with: again) || next.key == a[first].key || before.last?.key == a[last].key else { return false }
        // Without a word that takes it back nothing that counts may go: no "not", no
        // number, no name, and no order ("fix the login bug fix the signup bug").
        let novel = spoken.filter { ![.small, .filler].contains(a[$0].kind) && !again.contains(a[$0].key) }
        if novel.contains(where: { a[$0].kind != .content || a[$0].isName }) { return false }
        if !novel.isEmpty, a[first].kind != .small && !begins || person(a[first].key) != nil { return false }
        let hasComma = between(a, gone.upperBound, said).contains(",") || spoken.dropFirst().contains { between(a, $0, said).contains(",") }
        return novel.count <= (hasComma ? 1 : 2)
    }

    // MARK: Putting words back

    /// Puts single words back the way they were said. Only for the simple case:
    /// a word or two in one or two places, away from numbers and signs. Nil
    /// means that the whole sentence has to go back.
    private static func mend(_ from: String, _ to: String, _ findings: [Judged]) -> String? {
        let simple: Set<Reason> = [.added, .name, .limit, .person, .swearing, .lost, .force]
        guard findings.allSatisfy({ simple.contains($0.finding.reason) && $0.place != nil }), language(from) == nil else { return nil }
        let a = SpokenWords.read(from), b = SpokenWords.read(to)
        var places: [Place] = []
        for place in findings.compactMap(\.place) where !places.contains(where: { $0.gone == place.gone && $0.new == place.new }) { places.append(place) }
        guard (1...2).contains(places.count) else { return nil }
        var text = to
        for place in places.sorted(by: { $0.new.lowerBound > $1.new.lowerBound }) {
            var (gone, new) = (place.gone, place.new)
            // "don't" is two words in one place: take the other one along.
            func shares(_ words: [SpokenWord], _ index: Int) -> Bool { index > 0 && index < words.count && words[index].range.overlaps(words[index - 1].range) }
            while gone.lowerBound > 0, new.lowerBound > 0, shares(a, gone.lowerBound) || shares(b, new.lowerBound) {
                gone = gone.lowerBound - 1..<gone.upperBound
                new = new.lowerBound - 1..<new.upperBound
            }
            while gone.upperBound < a.count, new.upperBound < b.count, shares(a, gone.upperBound) || shares(b, new.upperBound) {
                gone = gone.lowerBound..<gone.upperBound + 1
                new = new.lowerBound..<new.upperBound + 1
            }
            // Behind "Anna's" for "Anna is" nothing can be put back: "Anna's will join".
            func isShort(_ words: [SpokenWord], _ text: String, _ index: Int) -> Bool { index >= 0 && ["'s", "\u{2019}s"].contains { text[words[index].range].hasSuffix($0) } }
            if gone.lowerBound > 0, isShort(b, to, new.lowerBound - 1), !isShort(a, from, gone.lowerBound - 1) { return nil }
            let plain: (SpokenWord) -> Bool = { $0.kind != .number && $0.kind != .half && $0.kind != .negation }
            guard gone.count <= 4, new.count <= 4, a[gone].allSatisfy(plain), b[new].allSatisfy(plain), !gone.dropLast().contains(where: { endsSentence(a, $0, from) }) else { return nil }
            // The commas that were heard have to be there afterwards.
            let marks = { (part: Substring) in part.contains { ",;:.?!".contains($0) } }
            func hasMark(_ words: [SpokenWord], _ text: String, _ range: Range<Int>) -> Bool {
                guard range.lowerBound > 0, range.upperBound < words.count else { return false }
                let (start, end) = (words[range.lowerBound - 1].range.upperBound, words[range.upperBound].range.lowerBound)
                guard !range.isEmpty else { return start < end && marks(text[start..<end]) }
                let (first, last) = (words[range.lowerBound].range.lowerBound, words[range.upperBound - 1].range.upperBound)
                return start < first && marks(text[start..<first]) || last < end && marks(text[last..<end])
            }
            if hasMark(a, from, gone), !hasMark(b, to, new) { return nil }
            var words = gone.isEmpty ? "" : light(String(from[a[gone.lowerBound].range.lowerBound..<a[gone.upperBound - 1].range.upperBound])).trimmingCharacters(in: .whitespaces)

            if new.isEmpty {
                // More than a word or two, or a clause of its own, brings its commas along.
                guard !words.isEmpty, gone.count <= 2, ![gone.lowerBound, gone.upperBound].contains(where: { between(a, $0, from).contains { ",;:.?!".contains($0) } }) else { return nil }
                if new.lowerBound == 0 {
                    guard text.first?.isLetter == true else { return nil }
                    // The word that was first is not any more.
                    let isName = b.first.map { first in a.contains { $0.key == first.key && $0.isName } || to[first.range].dropFirst().contains(where: \.isUppercase) || first.key == "i" } ?? false
                    text = words.prefix(1).uppercased() + words.dropFirst() + " " + (isName ? text : text.prefix(1).lowercased() + text.dropFirst())
                } else {
                    let place = b[new.lowerBound - 1].range.upperBound
                    guard isFree(to, place) else { return nil }
                    text.insert(contentsOf: " " + words, at: at(place, to, text))
                }
                continue
            }
            let lower = b[new.lowerBound].range.lowerBound, upper = b[new.upperBound - 1].range.upperBound
            guard isFree(to, lower), isFree(to, upper) else { return nil }
            if to[lower].isUppercase, new.lowerBound == 0 { words = words.prefix(1).uppercased() + words.dropFirst() }
            var range = at(lower, to, text)..<at(upper, to, text)
            if words.isEmpty {
                if range.upperBound < text.endIndex, text[range.upperBound] == " " { range = range.lowerBound..<text.index(after: range.upperBound) }
                else if range.lowerBound > text.startIndex { range = text.index(before: range.lowerBound)..<range.upperBound }
            }
            text.replaceSubrange(range, with: words)
        }
        text = withoutCrumbs(text)
        if to.first?.isUppercase == true, let first = text.first, first.isLowercase { text = first.uppercased() + text.dropFirst() }
        // A word that now stands beside itself was not put back, it was doubled.
        func doubled(_ words: [SpokenWord]) -> Int { zip(words, words.dropFirst()).filter { $0.key == $1.key }.count }
        return doubled(SpokenWords.read(text)) > doubled(a) ? nil : text
    }

    /// Only a space, a quote, a bracket or an ordinary mark touches this place.
    /// Next to any other sign ("$", "%", a degree sign, "<", "10x", "fetch_user") a word cannot be taken out alone.
    private static func isFree(_ text: String, _ index: String.Index) -> Bool {
        func isPlain(_ character: Character) -> Bool { character.isWhitespace || ".,;:!?\"'()[]\u{201C}\u{201D}\u{2018}\u{2019}".contains(character) }
        let before = index > text.startIndex ? text[text.index(before: index)] : " ", after = index < text.endIndex ? text[index] : " "
        // One of the two is the word itself.
        return (isPlain(before) || before.isLetter) && (isPlain(after) || after.isLetter)
    }

    /// The same place in a copy that only differs further back.
    private static func at(_ index: String.Index, _ original: String, _ copy: String) -> String.Index {
        copy.index(copy.startIndex, offsetBy: original.distance(from: original.startIndex, to: index))
    }

    /// A line or bracket with nothing left in it after a word was taken out.
    private static func withoutCrumbs(_ text: String) -> String {
        var text = text
        for (pattern, with) in [("\\[\\s*\\]|\\(\\s*\\)", ""), ("(?m)^[ \t]*[-*\u{2022}]?[ \t]*[\\[\\](),;:.]+[ \t]*$\\n?", ""), ("\\n{3,}", "\n\n"),
            // "Thanks,. I'll look", "so , we"
            ("[,;:][ \t]*([.?!])", "$1"), ("([,;:])[ \t]*,", "$1"), ("(?<=\\w)[ \t]+([,;](?=\\s))", "$1"),
        ] {
            text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Likeness

    /// Takes out what is a known spelling for something that sounded like it.
    private static func withoutTerms(_ lost: [SpokenWord], _ added: [SpokenWord], _ rules: Rules) -> ([SpokenWord], [SpokenWord]) {
        var (lost, added) = (lost, added)
        for spelling in rules.spellings {
            guard let at = added.indices.first(where: { start in
                start + spelling.count <= added.count && zip(added[start...], spelling).allSatisfy { $0.key == $1 }
            }) else {
                // Part of a longer name: "Ilse" of "Ilse Brandt" while "Brandt" was heard right.
                for word in added where spelling.contains(word.key) {
                    if let index = lost.firstIndex(where: { likeness([$0], [word.key], rules) != nil }) {
                        lost.remove(at: index)
                        added.removeAll { $0.range == word.range && $0.key == word.key }
                    }
                }
                continue
            }
            var best: (score: Double, range: Range<Int>)?
            for start in lost.indices {
                for end in start..<min(lost.count, start + spelling.count + 3) {
                    guard let score = likeness(Array(lost[start...end]), spelling, rules) else { continue }
                    if score > (best?.score ?? 0) { best = (score, start..<end + 1) }
                }
            }
            guard let best else { continue }
            lost.removeSubrange(best.range)
            added.removeSubrange(at..<at + spelling.count)
        }
        return (lost, added)
    }

    /// Whether these words may be the known spelling, heard wrong, and how much
    /// alike they are. Nil for no: a half is not enough, hearing may have said
    /// that it was another word, and a name that is spelled like a name is
    /// somebody else. A misheard form of the Directory was replaced before.
    private static func likeness(_ heard: [SpokenWord], _ spelling: [String], _ rules: Rules) -> Double? {
        let (said, wanted) = (heard.map(\.key).joined(), spelling.joined())
        // What is no word at all was surely something else: "shivon" may be Siobhan. "openindex" is two words.
        let isWord = heard.count > 1 || English.isKnown(said) || isCompound(said) || isName(heard[0], rules)
        guard sounds(said, wanted, atLeast: isWord ? FixRule.alike : 0.6), !isNotMeant(said, wanted, rules) else { return nil }
        // Word for word. "graph anna" is no Anna.
        if heard.count == spelling.count, zip(heard, spelling).contains(where: { $0.key != $1 && isName($0, rules) }) { return nil }
        return likeness(said, wanted)
    }

    private static func isCompound(_ word: String) -> Bool {
        guard word.count >= 6 else { return false }
        return (3...word.count - 3).contains { English.isPlain(String(word.prefix($0))) && English.isPlain(String(word.dropFirst($0))) }
    }

    private static func isNotMeant(_ said: String, _ wanted: String, _ rules: Rules) -> Bool {
        rules.known.notMeant.contains { pair in
            let (heard, word) = (VocabularyText.key(pair.heard), VocabularyText.key(pair.wanted))
            return (word == wanted || word.contains(wanted) && wanted.count >= 3) && (heard == said || said.count >= 3 && heard.contains(said) || heard.count >= 3 && said.contains(heard))
        }
    }

    /// Somebody's name, or another one everybody knows, written the way it is.
    private static func isName(_ word: SpokenWord, _ rules: Rules) -> Bool {
        rules.known.names.contains(word.key) || word.isName && (English.isFirstName(word.key) || English.isListed(word.key) && !English.isPlain(word.key))
    }

    /// The same word in another form or spelling, and not one name for another.
    private static func isSame(_ a: SpokenWord, _ b: SpokenWord, _ rules: Rules) -> Bool {
        guard SpokenWords.alike(a.key, b.key) else { return false }
        if a.key == b.key { return true }
        if isNotMeant(a.key, b.key, rules) { return false }
        return !isName(a, rules) || a.key + "s" == b.key || b.key + "s" == a.key
    }

    /// Two spellings, as letters without spaces, that could be one word heard twice.
    static func sounds(_ a: String, _ b: String, atLeast: Double = FixRule.alike) -> Bool {
        guard likeness(a, b) >= atLeast else { return false }
        // "cat" and "Kate": with few sounds in it the letters have to fit as well.
        return bones(a).count >= 3 || VocabularyText.similarity(a, b) >= 0.5
    }

    /// How alike two spellings look, or sound when the vowels are left out.
    static func likeness(_ a: String, _ b: String) -> Double {
        max(VocabularyText.similarity(a, b), VocabularyText.similarity(bones(a), bones(b)) * 0.95)
    }

    private static func bones(_ word: String) -> String {
        var text = word
        for (from, to) in [("ph", "f"), ("ck", "k"), ("sch", "s"), ("sh", "s"), ("ch", "k"), ("th", "t"), ("c", "k"), ("z", "s"), ("w", "v"), ("d", "t")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        var result = ""
        for letter in text where !"aeiouyh".contains(letter) && result.last != letter { result.append(letter) }
        return result.isEmpty ? text : result
    }

    // MARK: Questions

    private static let openers: Set<String> = [
        "who", "what", "when", "where", "why", "how", "which", "whose", "is", "are", "am", "was", "were", "do", "does", "did", "can", "could", "will",
        "would", "should", "shall", "may", "might", "have", "has", "had", "any", "really", "right", "ok", "huh",
    ]

    private static let asking: Set<String> = ["who", "what", "when", "where", "why", "how", "which", "whose"]
    private static let turned: Set<String> = [
        "is", "are", "am", "was", "were", "do", "does", "did", "can", "could", "will", "would", "should", "shall", "has", "have", "had", "may", "might",
    ]

    /// Sentences that ask something, with a mark or by their form.
    static func questions(_ text: String) -> Int { CleanupPieces.sentences(text).filter(isAsked).count }

    /// "is it done", "how do I revert": the verb stands in front of who does it.
    static func isAsked(_ sentence: String) -> Bool {
        if sentence.contains("?") { return true }
        let all = SpokenWords.read(sentence)
        let words = Array(all.drop { $0.kind == .filler || ["so", "and", "but", "ok", "well", "hey", "yes", "also", "then", "or"].contains($0.key) })
        guard words.count >= 3 else { return false }
        func isSubject(_ word: SpokenWord) -> Bool { word.isName || person(word.key) != nil || ["it", "this", "that", "there", "the", "these", "those", "a", "an", "my", "our", "your", "anybody", "somebody", "everybody"].contains(word.key) }
        if asking.contains(words[0].key) {
            // "What is ...", "how many ... are there"; not "what I need is" and "when you arrive".
            return turned.contains(words[1].key) || ["many", "much", "long", "far", "often", "old", "big"].contains(words[1].key) && words.contains { turned.contains($0.key) }
        }
        guard turned.contains(words[0].key), isSubject(words[1]) else { return false }
        // "Do the dishes" and "Have a look" are orders. "Can you, I need you to" broke off.
        if ["do", "have"].contains(words[0].key), !["you", "we", "they", "i"].contains(words[1].key) { return false }
        return !between(words, 2, sentence).contains(",")
    }

    /// Some part of it could be a question: it was heard as one, or a clause
    /// starts or ends the way questions do.
    static func soundsLikeQuestion(_ text: String) -> Bool {
        if text.contains("?") { return true }
        for clause in text.split(whereSeparator: { ",.;:!\n".contains($0) }) {
            let words = SpokenWords.read(String(clause)).filter { $0.kind != .filler }.map(\.key)
            let start = words.drop { ["so", "and", "but", "ok", "well", "hey", "yes", "also", "then", "like", "or", "you", "know"].contains($0) }
            if let first = start.first, openers.contains(first) { return true }
            if words.count >= 3, let first = words.first, words.dropFirst().prefix(2).contains(where: openers.contains), first == "hey" || first == "hi" { return true }
            if words.count == 1, openers.contains(words[0]) { return true }
        }
        // Without punctuation a question can start anywhere.
        return !text.contains(where: { ",.;:!".contains($0) }) && SpokenWords.read(text).contains { openers.contains($0.key) }
    }
}
