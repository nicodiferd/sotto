import Foundation

/// The names of one project and how they are said: "dictation controller" for
/// DictationController, "index dot t s" for index.ts. In memory only.
struct ProjectWords: Equatable, Sendable {
    /// A type or a file.
    struct Name: Equatable, Sendable {
        /// As it is written.
        let text: String
        /// Its words, lowercased: ["dictation", "controller"].
        let parts: [String]
        /// "swift" for a file. A file is only meant when its ending is said.
        let ending: String?
        /// Its words are said every day ("last word", "API key"), or the project
        /// itself uses them as plain words ("meeting notes"). Then only a sentence
        /// that points at the name means it.
        let isPlain: Bool
    }

    /// Names the owner wrote themselves where Sotto had written the words, and
    /// names they changed back. By `Name.text`.
    var allowed: Set<String> = []
    var refused: Set<String> = []

    var project: String
    var branch: String?
    /// Unusual words to listen for, about 80, the most telling first.
    var listen: [String]
    private(set) var names: [String: Name]

    static let mostListened = 80

    init(project: String, branch: String? = nil, listen: [String] = [], types: [String] = [], files: [String] = [], prose: String = "", isEveryday: (String) -> Bool = { _ in false }) {
        self.project = project
        self.branch = branch
        self.listen = Array(listen.prefix(Self.mostListened))
        let plain = Listening.row(prose)
        var names: [String: Name] = [:]
        var double = Set<String>()
        func add(_ name: Name) {
            let key = name.parts.joined() + (name.ending.map { "." + $0 } ?? "")
            if let there = names[key], there.text != name.text { double.insert(key) }
            names[key] = name
        }
        for type in types {
            let parts = Self.parts(type)
            // One word alone ("Store") is said far more often than meant.
            guard parts.count >= 2 else { continue }
            let isPlain = plain.contains(" " + parts.joined(separator: " ") + " ") || Self.pieces(type).allSatisfy { Self.isOrdinary($0, isEveryday) }
            add(Name(text: type, parts: parts, ending: nil, isPlain: isPlain))
        }
        for file in files {
            guard let dot = file.lastIndex(of: "."), dot > file.startIndex else { continue }
            let (base, ending) = (String(file[..<dot]), file[file.index(after: dot)...].lowercased())
            let parts = Self.parts(base)
            guard !parts.isEmpty, Self.spokenEndings[ending] != nil else { continue }
            add(Name(text: file, parts: parts, ending: ending, isPlain: false))
        }
        // Two names that sound the same: neither.
        for key in double { names[key] = nil }
        self.names = names
    }

    /// "HTTPServer_v2" as ["http", "server", "v", "2"].
    static func parts(_ name: String) -> [String] {
        var parts: [String] = []
        var word = ""
        let letters = Array(name)
        func close() {
            if !word.isEmpty { parts.append(word.lowercased()) }
            word = ""
        }
        for (index, letter) in letters.enumerated() {
            guard letter.isLetter || letter.isNumber else {
                close()
                continue
            }
            if let before = word.last {
                let next = index + 1 < letters.count ? letters[index + 1] : " "
                if letter.isNumber != before.isNumber || letter.isUppercase && (before.isLowercase || before.isUppercase && next.isLowercase) { close() }
            }
            word.append(letter)
        }
        close()
        return parts
    }

    /// The words of a name as they are written in it: "HTTPServer" as HTTP and Server.
    static func pieces(_ name: String) -> [String] {
        var rest = name[...]
        return parts(name).compactMap { part in
            guard let range = rest.range(of: part, options: .caseInsensitive) else { return nil }
            defer { rest = rest[range.upperBound...] }
            return String(rest[range])
        }
    }

    /// A word that is said without meaning a name. Short forms ("API", "UI")
    /// and tools everybody talks about count too: "the API key" is no type.
    static func isOrdinary(_ piece: String, _ isEveryday: (String) -> Bool) -> Bool {
        let word = piece.lowercased()
        return word.count <= 3 || piece.count <= 5 && piece == piece.uppercased() || common.contains(word) || VocabularyMiner.isShorthand(word)
            || English.isPlain(word) || isEveryday(word)
    }

    private static let common: Set<String> = [
        "github", "gitlab", "docker", "python", "swift", "javascript", "typescript", "java", "kotlin", "rust", "ruby", "react", "node", "postgres", "sqlite",
        "redis", "linux", "macos", "iphone", "ipad", "android", "google", "apple", "slack", "discord", "claude", "openai", "chatgpt", "gemini", "xcode",
        "markdown", "regex", "async", "config", "admin", "website", "email", "online", "offline", "video", "audio", "login", "logout", "signup", "homepage",
        "username", "filename", "backend", "frontend", "startup", "podcast", "wifi", "bluetooth", "webhook", "changelog", "metadata", "timestamp", "emoji",
        "laptop", "desktop", "smartphone", "screenshot", "dropdown", "checkbox", "tooltip", "popup", "navbar", "sidebar", "onboarding", "upload", "download",
    ]

    /// The ways an ending is said, as words.
    static let spokenEndings: [String: [[String]]] = [
        "swift": [["swift"]], "ts": [["ts"], ["t", "s"]], "tsx": [["tsx"], ["t", "s", "x"]], "js": [["js"], ["j", "s"]],
        "jsx": [["jsx"], ["j", "s", "x"]], "mjs": [["mjs"], ["m", "j", "s"]], "py": [["py"], ["p", "y"], ["pie"]], "md": [["md"], ["m", "d"]],
        "json": [["json"], ["jason"]], "yml": [["yml"], ["yaml"], ["y", "m", "l"]], "yaml": [["yaml"], ["yml"]], "toml": [["toml"], ["tom", "l"]],
        "sh": [["sh"], ["s", "h"]], "sql": [["sql"], ["sequel"], ["s", "q", "l"]], "css": [["css"], ["c", "s", "s"]], "html": [["html"], ["h", "t", "m", "l"]],
        "rs": [["rs"], ["r", "s"]], "go": [["go"]], "rb": [["rb"], ["r", "b"]], "java": [["java"]], "kt": [["kt"], ["k", "t"]], "c": [["c"]],
        "h": [["h"]], "cpp": [["cpp"], ["c", "p", "p"]], "vue": [["vue"], ["view"]], "txt": [["txt"], ["t", "x", "t"], ["text"]],
        "plist": [["plist"], ["p", "list"]], "csv": [["csv"], ["c", "s", "v"]],
    ]

    // What in a sentence says that a name is meant, and not the everyday words.

    /// "the last word struct", "the home view component"
    private static let kinds: Set<String> = ["class", "struct", "enum", "protocol", "typealias", "interface", "component", "actor"]
    /// "the last word class", but not "my catch up class".
    private static let pointers: Set<String> = ["the", "this", "that", "in", "of", "from", "to", "and", ""]
    /// "in dictation controller", "open dictation controller"
    private static let places: Set<String> = ["in", "inside", "into", "from", "open", "edit", "rename", "refactor", "extend", "subclass", "import"]
    /// These also with "the": nobody refactors anything but code.
    private static let codeVerbs: Set<String> = ["refactor", "subclass", "instantiate", "rename"]
    /// Last words of names that are things in a program. "in dark mode", "in
    /// real time" and "open meeting notes" are how people talk.
    private static let roles: Set<String> = [
        "controller", "manager", "handler", "parser", "reader", "writer", "builder", "loader", "picker", "importer", "exporter", "provider", "factory",
        "delegate", "coordinator", "repository", "adapter", "wrapper", "renderer", "formatter", "encoder", "decoder", "scheduler", "watcher", "listener",
        "observer", "dispatcher", "router", "middleware", "reducer", "validator", "generator", "iterator", "buffer", "cache", "client", "driver", "view",
        "model", "helper", "util", "utils", "tests", "spec", "resolver", "tokenizer", "recorder", "transcriber", "cleaner",
    ]
    /// The few of them that are hardly ever said about anything but a program.
    /// These are also pointed at with "the": "open the dictation controller",
    /// "look at the request handler". In 1.3 million words of ordinary English,
    /// with a type for every pair of words there is, that would touch about ten
    /// places. "View", "model" and "manager" are not among them on purpose.
    private static let programRoles: Set<String> = [
        "controller", "handler", "parser", "repository", "renderer", "formatter", "encoder", "decoder", "scheduler", "middleware", "reducer", "validator",
        "iterator", "resolver", "tokenizer", "transcriber",
    ]
    /// What may follow a name that was pointed at. "Open case manager files" goes on.
    private static let followers: Set<String> = [
        "and", "or", "to", "so", "then", "because", "but", "when", "where", "if", "with", "for", "is", "has", "does", "which", "that", "please", "again",
        "now", "instead", "first", "next", "after", "before", "there", "too", "as", "we", "i", "you", "it",
    ]
    private static let articles: Set<String> = ["a", "an", "another", "some", "any", "every", "each", "more", "no"]

    struct Result: Equatable {
        var text: String
        /// What was put in, to be kept letter by letter by whatever comes after.
        var kept: [String] = []
    }

    /// Writes spoken names as they are spelled. Whole words only, the longest
    /// name first, and only names that nothing else in the project sounds like.
    /// Everyday words stay words unless the sentence points at the name: a
    /// missed name is a small annoyance, a changed sentence is not.
    func apply(to text: String) -> Result {
        guard !names.isEmpty else { return Result(text: text) }
        struct Word { var text: String; var range: Range<String.Index> }
        var words: [Word] = []
        var start: String.Index?
        for index in text.indices {
            let isWord = text[index].isLetter || text[index].isNumber
            if isWord, start == nil { start = index }
            if !isWord, let from = start {
                words.append(Word(text: text[from..<index].lowercased(), range: from..<index))
                start = nil
            }
        }
        if let from = start { words.append(Word(text: text[from...].lowercased(), range: from..<text.endIndex)) }

        /// What stands between a word and the one before.
        func gap(_ index: Int) -> Substring { text[words[index - 1].range.upperBound..<words[index].range.lowerBound] }
        func isJoined(_ index: Int) -> Bool { let gap = gap(index); return gap.allSatisfy { $0 == " " || $0 == "-" || $0 == "_" } && gap.count <= 1 }

        /// The word after an ending that starts at `index`: " dot swift" or ".swift".
        func ending(from index: Int) -> (ending: String, end: Int)? {
            guard index < words.count else { return nil }
            var next = index
            if words[index].text == "dot", isJoined(index) { next = index + 1 } else if gap(index) != "." { return nil }
            var best: (ending: String, end: Int)?
            for (ending, ways) in Self.spokenEndings {
                for way in ways where next + way.count <= words.count {
                    guard (0..<way.count).allSatisfy({ words[next + $0].text == way[$0] && ($0 == 0 || isJoined(next + $0) || gap(next + $0) == ".") }) else { continue }
                    if next + way.count > best?.end ?? 0 || next + way.count == best?.end && ending == way.joined() { best = (ending, next + way.count) }
                }
            }
            return best
        }

        var result = Result(text: "")
        /// Pointed at earlier in this text: from then on the words mean the name.
        var pointed = Set<String>()
        var copied = text.startIndex
        var index = 0
        while index < words.count {
            var match: (name: Name, end: Int)?
            var joined = ""
            for end in index..<min(words.count, index + 7) {
                if end > index, !isJoined(end) { break }
                joined += words[end].text
                guard joined.count <= 60 else { break }
                if let ending = ending(from: end + 1), let name = name(joined, ending.ending) {
                    match = (name, ending.end)
                } else if let name = names[joined], name.ending == nil, isMeant(name, index, end) {
                    match = (name, end + 1)
                }
            }
            guard let match else {
                index += 1
                continue
            }
            let range = words[index].range.lowerBound..<words[match.end - 1].range.upperBound
            result.text += text[copied..<range.lowerBound] + match.name.text
            if text[range] != match.name.text { result.kept.append(match.name.text) }
            copied = range.upperBound
            index = match.end
        }
        result.text += text[copied...]
        return result

        func isMeant(_ name: Name, _ from: Int, _ to: Int) -> Bool {
            if refused.contains(name.text) { return false }
            // Said right already, only to be known.
            if text[words[from].range.lowerBound..<words[to].range.upperBound] == name.text { return true }
            let before = from > 0 && isJoined(from) ? words[from - 1].text : ""
            let after = to + 1 < words.count && isJoined(to + 1) ? words[to + 1].text : ""
            func points() -> Bool {
                if kindsAfter(after), Self.pointers.contains(before) { return true }
                if let last = name.parts.last, Self.programRoles.contains(last), after.isEmpty || after == "file" || Self.followers.contains(after), isLookedAt(from) {
                    return true
                }
                // Everything below names it at the end of what is said about it.
                guard after.isEmpty || Self.followers.contains(after) else { return false }
                let second = from > 1 && isJoined(from) && isJoined(from - 1) ? words[from - 2].text : ""
                if ["struct", "enum", "typealias"].contains(before) || before == "class" && ["the", "this", "new"].contains(second) { return true }
                if ["called", "named"].contains(before), Self.kinds.union(["function", "method", "type", "module"]).contains(second) { return true }
                guard let last = name.parts.last, Self.roles.contains(last) else { return false }
                return Self.places.contains(before) || before == "the" && Self.codeVerbs.contains(second)
            }
            if points() {
                pointed.insert(name.text)
                return true
            }
            if pointed.contains(name.text), ["the", "this", "that"].contains(before) { return true }
            if allowed.contains(name.text) { return !Self.articles.contains(before) }
            return !name.isPlain && !(name.parts.count == 2 && Self.articles.contains(before))
        }
        /// "open", "edit", "rename", "in", "go to" or "look at" in front, with or without "the".
        func isLookedAt(_ from: Int) -> Bool {
            var index = from - 1
            func word(_ index: Int) -> String { index >= 0 && isJoined(index + 1) ? words[index].text : "" }
            if word(index) == "the" { index -= 1 }
            switch word(index) {
            case "open", "edit", "rename", "in": return true
            case "to": return word(index - 1) == "go"
            case "at": return ["look", "looking"].contains(word(index - 1))
            default: return false
            }
        }
        func kindsAfter(_ word: String) -> Bool { Self.kinds.contains(word) }
    }

    /// ".yml" and ".yaml" are said the same way.
    private func name(_ base: String, _ ending: String) -> Name? {
        if let found = names[base + "." + ending] { return found }
        let twins = ["yml": "yaml", "yaml": "yml"]
        return twins[ending].flatMap { names[base + "." + $0] }
    }
}
