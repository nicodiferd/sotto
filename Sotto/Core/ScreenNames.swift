import Foundation
import NaturalLanguage

/// Picks names and unusual words out of what is on screen. Only these leave
/// the reader, never a sentence: a small language model that sees text from
/// the screen repeats it.
enum ScreenNames {
    /// More would crowd out the owner's own words.
    static let limit = 40

    /// `near` is around the cursor and counts for more than the rest of the window.
    static func pick(near: [String], window: [String], isKnown: @escaping (String) -> Bool = isEveryday) -> [String] {
        var score: [String: Double] = [:]
        var order: [String] = []
        func add(_ name: String, _ weight: Double) {
            let key = name.lowercased()
            if score[key] == nil { order.append(name) }
            score[key, default: 0] += weight
        }
        for (texts, weight) in [(near, 4.0), (window, 1.0)] {
            for text in texts.prefix(400) {
                let text = String(text.prefix(8_000))
                for name in people(in: text) { add(name, weight * 1.5) }
                for word in unusual(in: text, isKnown: isKnown) { add(word, weight) }
            }
        }
        let ranked = order.enumerated().sorted {
            let (a, b) = (score[$0.element.lowercased()] ?? 0, score[$1.element.lowercased()] ?? 0)
            return a != b ? a > b : $0.offset < $1.offset
        }
        return Array(ranked.map(\.element).prefix(limit))
    }

    // MARK: Names

    /// People, places and organizations, as Apple's tagger sees them. It makes
    /// mistakes in both directions, so each word also has to look like a name.
    static func people(in text: String) -> [String] {
        guard text.count >= 3 else { return [] }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var names: [String] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
            options: [.omitPunctuation, .omitWhitespace, .joinNames]
        ) { tag, range in
            guard let tag, [.personalName, .organizationName, .placeName].contains(tag) else { return true }
            let words = text[range].split(whereSeparator: \.isWhitespace).map { trimmed(String($0)) }
            guard (1...3).contains(words.count), words.allSatisfy(looksLikeName), words.joined().count >= 3 else { return true }
            // A name the tagger takes for one may be a sentence's first word.
            if words.count == 1, isOrdinary(words[0]) { return true }
            names.append(words.joined(separator: " "))
            return true
        }
        return names
    }

    /// The first word of a sentence is a name there, also when it is an ordinary word otherwise.
    static func isName(_ word: String, startOf text: String) -> Bool {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        guard let start = text.firstIndex(where: \.isLetter) else { return false }
        let (tag, _) = tagger.tag(at: start, unit: .word, scheme: .nameType)
        return tag == .personalName || tag == .placeName || tag == .organizationName
    }

    private static func looksLikeName(_ word: String) -> Bool {
        guard word.first?.isUppercase == true, word.count <= 24 else { return false }
        return word.allSatisfy { $0.isLetter || $0 == "'" || $0 == "\u{2019}" || $0 == "-" }
    }

    private static func trimmed(_ word: String) -> String {
        var word = word.trimmingCharacters(in: .punctuationCharacters)
        for ending in ["'s", "\u{2019}s"] where word.hasSuffix(ending) { word = String(word.dropLast(2)) }
        return word
    }

    // MARK: Unusual words

    private static let pattern = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}@#/\\\\._-])\\p{L}[\\p{L}\\p{N}]*(?:[-.]\\p{L}[\\p{L}\\p{N}]*)*(?![\\p{L}\\p{N}@/\\\\_-])")

    /// Words that no list of English knows and that somebody could say:
    /// "Quillon", "kubectl", "SimpleFIN", but no ids, hashes or shouting.
    static func unusual(in text: String, isKnown: (String) -> Bool) -> [String] {
        let source = text as NSString
        var result: [String] = []
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let word = source.substring(with: match.range)
            guard isSayable(word), !isKnown(word.lowercased()) else { continue }
            result.append(word)
        }
        return result
    }

    static func isSayable(_ word: String) -> Bool {
        guard (3...24).contains(word.count) else { return false }
        let letters = word.filter(\.isLetter)
        let digits = word.filter(\.isNumber).count
        guard letters.count >= 3, digits <= 2, word.unicodeScalars.allSatisfy({ $0.value < 0x250 }) else { return false }
        // Not a hash, an id or a key.
        let vowels = letters.lowercased().filter { "aeiouy\u{00E0}\u{00E1}\u{00E8}\u{00E9}\u{00EC}\u{00ED}\u{00F2}\u{00F3}\u{00F9}\u{00FA}\u{00E4}\u{00F6}\u{00FC}".contains($0) }.count
        let isAcronym = letters == letters.uppercased()
        if isAcronym { return letters.count <= 5 }
        return vowels > 0 && Double(vowels) / Double(letters.count) >= 0.15
    }

    // MARK: Everyday words

    static func isOrdinary(_ word: String) -> Bool { English.isOrdinary(word.lowercased()) }

    /// From the word lists that come with macOS, with the endings they leave
    /// out. Works on any thread, unlike the spell checker.
    static func isEveryday(_ word: String) -> Bool {
        if word.contains("-") || word.contains(".") {
            return word.split(whereSeparator: { $0 == "-" || $0 == "." }).allSatisfy { isEveryday(String($0)) }
        }
        if English.isListed(word) || modern.contains(word) { return true }
        for (ending, instead) in endings where word.hasSuffix(ending) && word.count - ending.count >= 3 {
            let stem = String(word.dropLast(ending.count))
            for add in instead where English.isListed(stem + add) || modern.contains(stem + add) { return true }
            // "planned", "stopping"
            if let last = stem.last, stem.dropLast().last == last, ["ed", "ing", "er", "est"].contains(ending),
                English.isListed(String(stem.dropLast())) { return true }
        }
        for start in ["un", "re", "non", "pre", "over", "under", "out", "mis", "sub", "auto"] where word.hasPrefix(start) && word.count - start.count >= 4 {
            if isEveryday(String(word.dropFirst(start.count))) { return true }
        }
        return false
    }

    private static let endings: [(String, [String])] = [
        ("ies", ["y"]), ("ied", ["y"]), ("ier", ["y"]), ("iest", ["y"]), ("ily", ["y"]), ("es", ["", "e"]), ("s", [""]), ("ed", ["", "e"]),
        ("ing", ["", "e"]), ("ings", ["", "e"]), ("er", ["", "e"]), ("ers", ["", "e"]), ("or", ["", "e"]), ("est", ["", "e"]), ("ly", ["", "le"]),
        ("able", ["", "e"]), ("ment", [""]), ("ments", [""]), ("ness", [""]), ("less", [""]), ("ize", ["", "y"]), ("izes", [""]), ("ized", [""]),
        ("ization", [""]), ("izing", [""]), ("ise", [""]), ("ised", [""]),
    ]

    /// Words younger than the lists (1934), as they are on every screen.
    private static let modern = Set("""
        app apps email emails online offline website websites web internet login logins logout username usernames password passwords inbox
        download downloads upload uploads software hardware laptop laptops smartphone smartphones desktop desktops screenshot screenshots
        browser browsers click clicks checkbox checkboxes dropdown toolbar sidebar navbar menu menus popup widget widgets emoji emojis
        video videos audio podcast podcasts blog blogs vlog wifi bluetooth hotspot chatbot chatbots bot bots ai api apis url urls html css
        json xml pdf pdfs csv gif gifs jpeg png svg sql database databases dataset datasets metadata backend frontend codebase repo repos
        commit commits git diff diffs refactor refactoring refactored debug debugging debugger bug bugs config configs setup plugin plugins
        runtime timestamp timestamps timezone todo todos workflow workflows workspace workspaces dashboard dashboards analytics startup
        startups freelancer onboarding offboarding feedback deadline deadlines multitasking brainstorm brainstorming follow-up followup
        voicemail text texting unsubscribe subscription unread preview previews reply replies ok okay etc vs admin admins info demo
        demos pro promo spreadsheet spreadsheets tax timeline timelines barcode weekend weekends teenager teenagers takeaway takeaways
        babysitter supermarket supermarkets airport airports airline airlines parking teammate teammates coworker coworkers lifestyle
        wellness gym yoga pizza pasta sushi burger burgers latte cappuccino smoothie broccoli zucchini movie movies tv tvs superhero sci-fi
        nonprofit nonprofits outsource outsourced override overrides default defaults delete deleted autosave autocomplete undo redo
        mon tue tues wed thu thur thurs fri sat sun jan feb mar apr jun jul aug sep sept oct nov dec am pm min mins sec secs hr hrs
        i'm i've i'll i'd don't can't won't isn't it's that's let's we're you're they're doesn't didn't wasn't couldn't shouldn't wouldn't
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
