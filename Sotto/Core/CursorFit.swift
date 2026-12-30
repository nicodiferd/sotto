import Foundation

/// Makes a dictated text fit the text around the cursor: the space before it,
/// a small letter in the middle of a sentence, no full stop when the sentence
/// goes on. Rules only, and when in doubt the text stays as it is.
enum CursorFit {
    /// `keeps` says whether a word is written with a capital anywhere, such as a name.
    static func fit(
        _ text: String, before: String, after: String, isSearch: Bool = false, keeps: (String) -> Bool = { _ in false }
    ) -> String {
        guard !text.isEmpty, !isCodeLine(line(endOf: before), line(startOf: after)) else { return text }
        // A number, a command or several lines: only the spaces can be wrong.
        guard !isTechnical(text) else { return spaced(text, before, after, isSearch) }
        var text = text
        let place = place(before, next: text.first)
        if place == .middle { text = lowered(text, before: before, keeps: keeps) }
        text = ended(text, place: place, after: after, isSearch: isSearch)
        return spaced(text, before, after, isSearch)
    }

    private static func spaced(_ text: String, _ before: String, _ after: String, _ isSearch: Bool) -> String {
        // "from:" waits for its name.
        let isPrefix = isSearch && before.last == ":"
        return (!isPrefix && needsSpace(before.last, before: before, text.first) ? " " : "") + text + (needsSpaceAfter(text.last, after.first) ? " " : "")
    }

    // MARK: Leave alone

    /// More than one line, a command, a path, an address or code: not a
    /// sentence, so nothing about it is wrong.
    static func isTechnical(_ text: String) -> Bool {
        if text.contains(where: \.isNewline) || text.contains("`") || isCode(text) { return true }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count == 1, let word = words.first else {
            // "git commit -m", "npm run build --watch"
            return words.contains { $0.hasPrefix("--") && $0.count > 2 || $0.count == 2 && $0.first == "-" && $0.last!.isLetter }
        }
        return isTechnicalWord(String(word))
    }

    /// "index.ts", "~/notes", "user_id", "a@b.com", "DictationController", "v2".
    private static func isTechnicalWord(_ word: String) -> Bool {
        let word = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"'()"))
        if word.contains(where: { "/\\@_~=#$&*<>{}[]|:".contains($0) || $0.isNumber }) { return true }
        return word.contains(".") || word.dropFirst().contains(where: \.isUppercase)
    }

    private static func isCode(_ text: String) -> Bool {
        if ["://", "::", "->", "=>", "()", "();", "&&", "||", "==", "!=", "</", "/>"].contains(where: text.contains) { return true }
        let signs = text.filter { "{}[];=<>$|\\".contains($0) }.count
        return signs >= 2 && Double(signs) / Double(max(text.count, 1)) > 0.05
    }

    private static let codeStart = try! NSRegularExpression(
        pattern: "^\\s*(?:(?:let|var|const|func|function|def|class|return|import|case)\\b.*[=\\[{;]|(?:if|for|while|switch) ?\\(.*[)&|=])")

    /// The line around the cursor is code. An arrow or two signs in a sentence do not make it that.
    private static func isCodeLine(_ before: String, _ after: String) -> Bool {
        let line = before + " " + after
        if codeStart.firstMatch(in: before, range: NSRange(before.startIndex..., in: before)) != nil { return true }
        if ["();", "};", "](", "){", ") {"].contains(where: line.contains), line.contains("=") || line.contains(";") || line.contains("{") { return true }
        let signs = line.filter { "{}[];=<>$|\\".contains($0) }.count
        return signs >= 5 && Double(signs) / Double(max(line.count, 1)) > 0.12 && !line.contains("==")
    }

    // MARK: Where in the sentence

    enum Place { case start, middle, unsure }

    private static let openers: Set<Character> = ["(", "[", "{", "\u{201C}", "\u{2018}", "\u{00AB}", "\u{00BF}", "\u{00A1}", "/", "\\", "@", "#", "$", "~", "_", "^", "\u{20AC}", "\u{00A3}"]
    private static let closers: Set<Character> = [")", "]", "}", "\u{201D}", "\u{2019}", "\u{00BB}", "\"", "'"]
    private static let enders: Set<Character> = [".", "!", "?", "\u{2026}", "\u{3002}", "\u{FF01}", "\u{FF1F}"]
    /// A full stop after these does not end a sentence.
    private static let short: Set<String> = [
        "e.g", "i.e", "vs", "approx", "incl", "excl", "resp", "cf", "ca",
    ]
    /// And after these only when a number follows: "House no. 12", but "Do you want it? No."
    private static let shortBeforeNumber: Set<String> = ["no", "nr", "nos", "fig", "vol", "pp", "ch"]

    /// Bullets, numbers, ticks, quotes and comment signs at the start of a line.
    private static let marker = try! NSRegularExpression(
        pattern: "^\\s*(?:(?:[-*+\u{2022}\u{2023}\u{25E6}\u{00B7}>|#%$]+|//+|/\\*+|--+|\\d{1,3}[.)]|[a-zA-Z][.)]|\\[[ xX]?\\])\\s*)+$")

    static func line(endOf text: String) -> String { String(text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? "") }
    static func line(startOf text: String) -> String { String(text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).first ?? "") }

    static func place(_ before: String, next: Character? = nil) -> Place {
        let line = line(endOf: before)
        var rest = Substring(line)
        while rest.last?.isWhitespace == true { rest.removeLast() }
        guard !rest.isEmpty, marker.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) == nil else { return .start }
        // A quote that opens here: a quoted sentence has its capital, quoted words do not.
        if let last = rest.last, "\"'\u{201C}\u{2018}\u{00AB}".contains(last), rest.dropLast().last.map({ $0.isWhitespace || "=:(".contains($0) }) ?? true {
            return rest.count == 1 ? .start : .unsure
        }
        // A person or a topic.
        if let last = rest.last, "@#".contains(last) { return .unsure }
        // What a closing bracket or quote says about the sentence is in front of it.
        while let last = rest.last, closers.contains(last), rest.count > 1 { rest.removeLast() }
        guard let last = rest.last else { return .start }
        if last == "." {
            let word = rest.dropLast().split(whereSeparator: { $0.isWhitespace || $0 == "(" }).last.map { $0.lowercased() } ?? ""
            return short.contains(word) || shortBeforeNumber.contains(word) && next?.isNumber == true ? .middle : .start
        }
        if enders.contains(last) { return .start }
        // "Subject: " or "He said: ": both ways are right somewhere.
        if last == ":" { return .unsure }
        if openers.contains(last) {
            while let sign = rest.last, openers.contains(sign) || markup.contains(sign) { rest.removeLast() }
            return rest.allSatisfy(\.isWhitespace) ? .start : .middle
        }
        if last.isLetter || last.isNumber || ",;-\u{2013}\u{2014}&+%".contains(last) || closers.contains(last) { return .middle }
        // After an emoji or anything else nobody can tell.
        return .unsure
    }

    // MARK: The first word

    /// "I", "I'm", "I'll".
    private static let pronoun = try! NSRegularExpression(pattern: "^I(?:['\u{2019}](?:m|ll|ve|d|s))?$")

    private static func lowered(_ text: String, before: String, keeps: (String) -> Bool) -> String {
        let end = text.firstIndex(where: \.isWhitespace) ?? text.endIndex
        let word = text[..<end].trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"()[]\u{201C}\u{201D}\u{2018}"))
        guard let first = text.firstIndex(where: { $0.isLetter || $0.isNumber }), first < end, text[first].isUppercase else { return text }
        let isPronoun = pronoun.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) != nil
        // Two capitals: an acronym or a product. "A" is an ordinary word.
        // Only words that begin sentences all day. Anything else may be a name:
        // Slack, Will, Swift and Polish are ordinary words as well.
        let plain = word.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        guard !isPronoun, !isTechnicalWord(word), beginnings.contains(plain) || request(text, before: before) != nil, !keeps(word)
        else { return text }
        return text[..<first] + text[first].lowercased() + text[text.index(after: first)...]
    }

    /// Left out on purpose, because they are names too: will, may, mark, march, go,
    /// word, numbers, pages, notes, things, teams, mail, find, next, signal, drive, meet.
    private static let beginnings = Set("""
        a an the this that these those it he she we you they my your his her its our their mine yours theirs i'm we're you're they're it's that's
        he's she's there's we've you've they've we'll you'll they'll it'll we'd you'd they'd let's
        and or but nor so yet because since although though unless until while when whenever where wherever if whether as than then once before after
        in on at by for from with without within into onto over under above below between among through during against about around across behind
        beside near off out up down toward towards along per via like unlike despite except
        is are was were be been being am do does did done has have had can could should would might must shall cannot can't couldn't shouldn't wouldn't
        don't doesn't didn't isn't aren't wasn't weren't haven't hasn't hadn't won't
        who whom whose which what why how
        not no yes never always often sometimes usually rarely seldom again also too very really quite rather almost nearly just only even still already
        soon later now today tomorrow yesterday tonight here there everywhere somewhere nowhere maybe perhaps probably possibly certainly definitely
        actually basically especially finally first second third last lastly however therefore otherwise instead meanwhile anyway besides hopefully
        unfortunately currently recently mostly mainly simply clearly obviously exactly together
        all any both each every either neither few many more most much several some such other another enough less least none nothing something
        anything everything nobody somebody anybody everybody everyone someone anyone people
        one two three four five six seven eight nine ten eleven twelve twenty thirty forty fifty hundred half
        please thanks thank okay ok sure ready sorry well
        make take give get put bring keep tell ask say said check add remove change send try use want need know think see look come wait write read
        call called open close start stop turn move
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    // MARK: Requests

    enum Request { case plain, alsoName }

    /// "Fix the login page": the text begins by asking for something. A verb that is
    /// a name as well ("Mark", "Park", "Render") needs a word in front that a request
    /// follows and one behind it that is asked for: "please" + "Mark the task as done".
    static func request(_ text: String, before: String) -> Request? {
        let words = text.split(whereSeparator: \.isWhitespace).prefix(2).map { bare($0) }
        guard let verb = words.first else { return nil }
        let next = words.count > 1 ? words[1] : ""
        if requests.contains(verb) {
            // "Switch is fun", "Build has a new page": not a request, so maybe a name.
            return ["is", "was", "has", "had", "will", "isn't", "wasn't"].contains(next) ? nil : .plain
        }
        guard namedRequests.contains(verb), objects.contains(next) || verb == "go" && ["to", "through", "back", "ahead", "over"].contains(next) else { return nil }
        let last = line(endOf: before).split(whereSeparator: \.isWhitespace).suffix(2).map { bare($0) }
        // "I need to" + "Mark it as done", but "Also send it to" + "Grant this afternoon".
        let isAsked = last.last == "to" ? last.count == 2 && wishes.contains(last[0]) : last.last.map(askers.contains) ?? false
        return isAsked ? .alsoName : nil
    }

    private static func bare(_ word: Substring) -> String {
        word.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"()[]\u{201C}\u{201D}\u{2018}"))
    }

    private static let requests = Set("""
        accept activate adapt adjust allow analyze answer append apply approve archive arrange assign attach avoid begin block book break build buy
        calculate cancel capture change choose clarify clean clear click clone collect combine commit compare compile complete configure confirm connect
        consider continue convert copy correct count cover create cut debug decide decline decrease define delete deploy describe design disable
        disconnect discuss display document double-check download draft drop duplicate edit email enable ensure enter estimate evaluate examine exclude
        expand explain export extend extract fill filter finish fix follow format forward gather generate group handle help hide highlight hold
        identify ignore implement import improve include increase initialize insert inspect install integrate investigate invite join label launch learn
        leave let limit list listen load lock log look lower maintain measure merge migrate modify monitor open optimize order organize outline paste pay
        pick plan point post prepare press prevent print prioritize proceed process produce propose provide publish pull push raise read reboot rebase
        rebuild recommend reconnect record redo reduce refactor refer refresh register reinstall reject release reload remember remind rename reopen
        reorder repeat rephrase replace reply report request rerun reschedule reset resize resolve respond restart restore restructure retry return
        reuse revert review revise rewrite roll rotate run save scan schedule scroll search select separate set share shorten show simplify skip solve
        sort specify split standardize store submit subscribe suggest summarize support switch sync tag teach test text tighten toggle track transfer
        translate treat trigger trim type undo uninstall unlock unsubscribe update upgrade upload validate verify view visit wire wrap
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// People, tools and languages by these names are about as common as the request.
    private static let namedRequests = Set("""
        bill bolt buffer chase dash drive fetch find go grant mark meet page park render ship signal sketch slack square word zip zoom
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// What is asked for begins like this.
    private static let objects: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those", "it", "them", "me", "us", "my", "your", "our", "his", "her", "their", "its", "all", "both",
        "every", "each", "any", "everything",
    ]
    /// "I asked Mark the other day" has none of these in front. "And" and "or" say nothing: "Anna and" + "Bill this week".
    private static let askers: Set<String> = [
        "please", "then", "you", "we", "i", "they", "just", "also", "don't", "not", "never", "can", "could", "should", "must", "would",
        "will", "let's", "first", "now",
    ]
    /// "To" after one of these is followed by something to do, and otherwise as likely by a person.
    private static let wishes: Set<String> = [
        "want", "wants", "wanted", "need", "needs", "needed", "have", "has", "had", "going", "like", "try", "trying", "how", "able", "remember", "forget", "forgot",
    ]

    // MARK: The full stop

    private static let stopWords = ["a.m.", "p.m.", "etc.", "inc.", "ltd.", "jr.", "sr.", "e.g.", "i.e.", "u.s.", "u.k.", "vs."]

    private static func ended(_ text: String, place: Place, after: String, isSearch: Bool) -> String {
        guard text.hasSuffix("."), !text.hasSuffix("..") else {
            // "Really?" in front of a question mark that is already there.
            if let last = text.last, "!?,;:".contains(last), after.first == last { return String(text.dropLast()) }
            return text
        }
        let next = line(startOf: after).first { !$0.isWhitespace }
        guard isSearch || next != nil else { return text }
        if let next, ".,;:!?\u{2026}".contains(next) { return String(text.dropLast()) }
        if stopWords.contains(where: { text.lowercased().hasSuffix($0) }) { return text }
        // A whole sentence in quotes or brackets.
        if !isSearch, place != .middle, let next, closers.contains(next) { return text }
        // A sentence of its own between two others keeps its end.
        if !isSearch, place == .start, let next, next.isUppercase || next.isNumber || "\"\u{201C}(".contains(next) { return text }
        return String(text.dropLast())
    }

    // MARK: Spaces

    /// Languages written without spaces between words.
    private static func isWide(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { (0x2E80...0xD7FF).contains($0.value) && !(0xAC00...0xD7A3).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) } ?? false
    }

    private static let markup: Set<Character> = ["*", "`", "=", "<"]

    private static func needsSpace(_ last: Character?, before: String, _ first: Character?) -> Bool {
        guard let last, let first, !last.isWhitespace, !first.isWhitespace else { return false }
        if openers.contains(last) || isWide(last) || isWide(first) { return false }
        // Marks that go around a text: these open one when nothing or a space is in front of them.
        if last == ">" { return !line(endOf: before).contains("<") }
        if markup.contains(last) {
            return before.reversed().drop { markup.contains($0) }.first.map { !$0.isWhitespace && !openers.contains($0) } ?? false
        }
        // "well-" waits for its other half; so does a dash without spaces.
        if last == "-" { return marker.firstMatch(in: line(endOf: before), range: NSRange(line(endOf: before).startIndex..., in: line(endOf: before))) != nil }
        if ".,;:!?)]}%\u{2026}\u{201D}".contains(first) { return false }
        if last == "\"" || last == "'" {
            // Straight quotes: this one opens when nothing or a space is in front of it.
            let rest = before.dropLast()
            return rest.last.map { !$0.isWhitespace && !openers.contains($0) && !"=:".contains($0) } ?? false
        }
        return true
    }

    private static func needsSpaceAfter(_ last: Character?, _ next: Character?) -> Bool {
        guard let last, let next, !last.isWhitespace, !next.isWhitespace else { return false }
        if isWide(last) || isWide(next) { return false }
        return next.isLetter || next.isNumber || "(\u{201C}\u{2018}\u{00AB}@#$\u{20AC}\u{00A3}&".contains(next)
    }
}
