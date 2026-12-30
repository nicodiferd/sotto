import Foundation

/// Made-up dictations and meetings of a realistic shape, the same on every run.
/// Word use follows how often words come up in speech: a few all the time, most
/// of them rarely.
struct SearchSample {
    struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    }

    static let names = [
        "Dana", "Chris", "Priya", "Tomasz", "Noor", "Zo\u{EB}", "Marek", "Ingrid", "Oluwaseun", "Beatriz", "Kwame",
        "Yuki", "Sam", "Renata", "Halvard", "Siobh\u{E1}n",
    ]

    private static let common = """
        the i to and a of that it in is you we so for on this be have with but was not are if can just like do what \
        they think at know as or there about will one then up from out would get when all some more need how go time \
        now yeah okay right really good want see make look week team work could take people thing next should back over
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    private static let topics = """
        budget roadmap latency invoice onboarding contract deployment migration schedule customer database prototype \
        recording transcript dashboard interview marketing quarterly renewal security compliance analytics design \
        research pipeline warehouse integration release feedback proposal shipping supplier inventory forecast hiring \
        calendar notebook microphone keyboard backup encryption calibration thermostat lighthouse greenhouse
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    private static let accented = [
        "caf\u{E9}", "r\u{E9}sum\u{E9}", "na\u{EF}ve", "se\u{F1}or", "\u{141}\u{F3}d\u{17A}", "\u{D8}resund", "\u{FC}ber",
        "fa\u{E7}ade", "jalape\u{F1}o", "S\u{E3}o", "cr\u{E8}me", "stra\u{DF}e", "\u{3B1}\u{3B8}\u{3AE}\u{3BD}\u{3B1}",
        "\u{43C}\u{43E}\u{441}\u{43A}\u{432}\u{430}", "\u{10D}e\u{161}tina", "sm\u{F6}rg\u{E5}s",
    ]

    var items: [SearchItem] = []
    var lines = 0

    /// `count` lines: about nine in ten said in meetings, the rest dictations,
    /// plus notes for each meeting and a Directory.
    init(lines count: Int, seed: UInt64 = 7) {
        var random = Random(state: seed)
        // Uncommon words come from the list macOS ships, so spellings are real.
        let list = (try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8)) ?? ""
        var rare: [String] = list.components(separatedBy: "\n").filter { word in
            (4...11).contains(word.utf8.count) && word.utf8.allSatisfy { $0 >= 0x61 && $0 <= 0x7A }
        }
        if rare.isEmpty { rare = Self.topics }
        rare.shuffle(using: &random)
        rare = Array(rare.prefix(24_000))

        func word() -> String {
            let roll = random.unit()
            if roll < 0.62 { return Self.common[Int(pow(random.unit(), 1.8) * Double(Self.common.count))] }
            if roll < 0.74 { return Self.topics[Int(pow(random.unit(), 1.3) * Double(Self.topics.count))] }
            if roll < 0.755 { return Self.names[Int(random.unit() * Double(Self.names.count))] }
            if roll < 0.765 { return Self.accented[Int(random.unit() * Double(Self.accented.count))] }
            if roll < 0.78 { return String(Int(random.unit() * 5_000)) }
            return rare[Int(pow(random.unit(), 2.2) * Double(rare.count))]
        }
        func sentence(_ range: ClosedRange<Int>) -> String {
            let length = range.lowerBound + Int(random.unit() * Double(range.count))
            var words = (0..<length).map { _ in word() }
            words[0] = words[0].prefix(1).uppercased() + words[0].dropFirst()
            if length > 9 { words[length / 2] += "," }
            return words.joined(separator: " ") + (random.unit() < 0.15 ? "?" : ".")
        }

        let start = Date(timeIntervalSince1970: 1_780_000_000)
        var made = 0
        var number = 0
        while made < count {
            number += 1
            let date = start.addingTimeInterval(-Double(number) * 7_300)
            if number % 3 != 0 {
                let text = sentence(8...45)
                var lines = [SearchItem.Line(id: "text", field: .text, text: text)]
                lines[0].speaker = "me"
                if number % 2 == 0 {
                    var original = lines[0]
                    original.id = "original"
                    original.field = .original
                    original.text = "um so " + text.lowercased().filter { !",.?".contains($0) }
                    lines.append(original)
                }
                items.append(
                    SearchItem(
                        key: "d:\(number)", source: .dictation, date: date, title: "Dictation", lines: lines,
                        speakers: ["me": "Me"], context: number % 4 == 0 ? "Mail" : "Slack"))
                made += 1
            } else {
                let size = min(count - made, 12 + Int(random.unit() * 60))
                let people = [Self.names[number % 16], Self.names[(number / 3 + 5) % 16]]
                var lines = [
                    SearchItem.Line(id: "title", field: .title, text: "\(word()) \(word()) sync"),
                    SearchItem.Line(id: "people", field: .people, text: people.joined(separator: ", ")),
                    SearchItem.Line(id: "note:0", field: .note, text: sentence(10...25)),
                    SearchItem.Line(id: "note:1", field: .note, text: sentence(6...15)),
                ]
                for index in 0..<size {
                    var line = SearchItem.Line(id: "\(number)-\(index)", field: .spoken, text: sentence(5...24))
                    line.start = Double(index) * 8
                    line.speaker = ["me", "s1", "s2"][Int(random.unit() * 3)]
                    lines.append(line)
                }
                items.append(
                    SearchItem(
                        key: "m:\(number)", source: .meeting, date: date, title: lines[0].text, lines: lines,
                        speakers: ["me": "Me", "s1": people[0], "s2": people[1]],
                        context: lines[0].text + " " + lines[1].text, with: lines[1].text))
                made += size
            }
        }
        lines = made
        for name in Self.names {
            items.append(
                SearchItem(
                    key: "t:\(name)", source: .entry, date: start, title: name,
                    lines: [.init(id: "entry", field: .entry, text: name), .init(id: "about", field: .about, text: "works on \(word())")]))
        }
    }
}

/// Compares today's search with the index, and the index with SQLite's own full
/// text search. Run with `Sotto --selftest --search-bench [lines,lines]`.
enum SearchBench {
    enum Kind: String, CaseIterable {
        case single = "single word"
        case apart = "two words apart"
        case phrase = "exact phrase"
        case misspelled = "misspelled"
        case named = "name plus topic"
        case accented = "accented, typed plain"
    }

    struct Question {
        var kind: Kind
        var typed: String
        var item: String
        var line: String
        /// What a right answer has to contain, folded.
        var wanted: [String]
        var speaker: String?
    }

    struct Answer {
        var item: String
        /// nil when only the whole meeting is returned.
        var line: String?
        /// Shown with a reason: a close spelling, words on nearby lines, or a
        /// word highlighted in the title, the people or the speaker.
        var marked = false
    }

    // MARK: Questions

    /// Questions with a known answer: each is made from one line of the sample.
    static func questions(_ sample: SearchSample, each: Int) -> [Question] {
        var random = SearchSample.Random(state: 99)
        var uses: [String: Int] = [:]
        var pool: [(item: Int, line: Int)] = []
        for (i, item) in sample.items.enumerated() where item.source != .entry {
            for (l, line) in item.lines.enumerated() {
                if line.field == .spoken || line.field == .text || line.field == .note { pool.append((i, l)) }
                if line.field != .original {
                    for word in Set(SearchText.tokens(line.text).map(\.text)) { uses[word, default: 0] += 1 }
                }
            }
        }
        func plain(_ text: String) -> Bool { text.utf8.allSatisfy { $0 >= 0x61 && $0 <= 0x7A } }
        var out: [Question] = []
        for kind in Kind.allCases {
            var made = 0
            var tries = 0
            while made < each, tries < each * 400 {
                tries += 1
                let spot = pool[Int(random.unit() * Double(pool.count))]
                let item = sample.items[spot.item]
                let line = item.lines[spot.line]
                let words = SearchText.tokens(line.text).filter { !$0.joined }.map(\.text)
                // People search for words they remember: not the most common ones.
                let telling = words.filter { plain($0) && $0.count >= 5 && uses[$0, default: 0] <= 8 }
                var question = Question(kind: kind, typed: "", item: item.key, line: line.id, wanted: [])
                switch kind {
                case .single:
                    guard let word = telling.randomElement(using: &random) else { continue }
                    question.typed = word
                    question.wanted = [word]
                case .apart:
                    let known = words.enumerated().filter { plain($0.element) && $0.element.count >= 5 }
                    guard let a = known.first, let b = known.last, b.offset - a.offset >= 2, a.element != b.element,
                        telling.contains(a.element) || telling.contains(b.element)
                    else { continue }
                    question.typed = "\(b.element) \(a.element)"
                    question.wanted = [a.element, b.element]
                case .phrase:
                    guard words.count >= 6 else { continue }
                    let at = Int(random.unit() * Double(words.count - 3))
                    let part = Array(words[at..<at + 3])
                    guard part.allSatisfy(plain), part.contains(where: { $0.count >= 5 }), line.text.lowercased().contains(part.joined(separator: " "))
                    else { continue }
                    question.typed = part.joined(separator: " ")
                    question.wanted = part
                case .misspelled:
                    guard let word = telling.filter({ $0.count >= 6 }).randomElement(using: &random) else { continue }
                    var letters = Array(word)
                    let at = 1 + Int(random.unit() * Double(letters.count - 2))
                    switch made % 4 {
                    case 0: letters.swapAt(at, at - 1)
                    case 1: letters.remove(at: at)
                    case 2: letters.insert(letters[at], at: at)
                    default: letters[at] = "aeiou".contains(letters[at]) ? "e" : "t"
                    }
                    guard String(letters) != word, uses[String(letters)] == nil else { continue }
                    question.typed = String(letters)
                    question.wanted = [word]
                case .named:
                    guard line.field == .spoken, let key = line.speaker, key != "me", let name = item.speakers[key],
                        let topic = telling.randomElement(using: &random)
                    else { continue }
                    question.typed = "\(name) \(topic)"
                    question.wanted = [topic]
                    question.speaker = name
                case .accented:
                    guard let word = SearchText.tokens(line.text).first(where: {
                        let raw = String(decoding: Array(line.text.utf8)[$0.start..<$0.end], as: UTF8.self)
                        return !$0.joined && plain($0.text) && raw.lowercased() != $0.text
                    })?.text, let other = telling.first(where: { $0 != word }) else { continue }
                    question.typed = "\(word) \(other)"
                    question.wanted = [word, other]
                }
                made += 1
                out.append(question)
            }
        }
        return out
    }

    // MARK: The contenders

    /// Search as it was before the index: the whole query as one piece of
    /// text, over dictations and meetings, newest first.
    static func before(_ query: String, _ items: [SearchItem]) -> [Answer] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return items.filter { item in
            item.lines.contains { $0.text.localizedCaseInsensitiveContains(needle) }
        }
        .map { Answer(item: $0.key, line: $0.source == .dictation ? "text" : nil) }
    }

    /// SQLite's full text search in an in-memory database, one row per line.
    final class FTS {
        let db: SQLiteDB
        init(_ items: [SearchItem]) throws {
            db = try SQLiteDB(path: ":memory:")
            try db.exec("""
                PRAGMA temp_store=MEMORY;
                CREATE VIRTUAL TABLE line USING fts5(
                    text, speaker, item UNINDEXED, id UNINDEXED, tokenize='unicode61 remove_diacritics 2', prefix='2 3');
                BEGIN;
                """)
            for item in items {
                for line in item.lines {
                    try db.run(
                        "INSERT INTO line VALUES (?,?,?,?)",
                        [
                            .text(line.text), .text(line.speaker.flatMap { item.speakers[$0] } ?? ""), .text(item.key),
                            .text(line.id),
                        ])
                }
            }
            try db.exec("COMMIT")
        }

        func search(_ query: String, phrase: Bool) -> [Answer] {
            let words = query.split(separator: " ").map { "\"\($0)\"" }
            guard !words.isEmpty else { return [] }
            let match = phrase ? "\"\(query)\"" : words.joined(separator: " ") + "*"
            return (try? db.query("SELECT item, id FROM line WHERE line MATCH ? ORDER BY rank LIMIT 50", [.text(match)]) {
                Answer(item: $0.text(0) ?? "", line: $0.text(1))
            }) ?? []
        }
    }

    // MARK: Scoring

    struct Score {
        var asked = 0
        var itemFound = 0
        var lineFound = 0
        var shown = 0
        var irrelevant = 0
        /// Irrelevant and not marked as a looser match.
        var misleading = 0
    }

    struct Reference {
        var items: [String: (item: SearchItem, lines: [String: Int])] = [:]
        init(_ sample: SearchSample) {
            for item in sample.items {
                items[item.key] = (item, Dictionary(uniqueKeysWithValues: item.lines.enumerated().map { ($1.id, $0) }))
            }
        }

        /// Whether a line really has what was asked for. A whole meeting counts when any line does.
        func isRelevant(_ answer: Answer, _ question: Question) -> Bool {
            guard let (item, index) = items[answer.item] else { return false }
            func fits(_ line: SearchItem.Line) -> Bool {
                let speaker = line.speaker.flatMap { item.speakers[$0] } ?? ""
                let words = SearchText.tokens(line.text + " " + speaker).map(\.text)
                guard question.wanted.allSatisfy({ wanted in words.contains { $0.hasPrefix(wanted) } }) else { return false }
                return question.speaker.map { words.contains(SearchText.fold($0)) } ?? true
            }
            if item.source == .dictation { return item.lines.contains(where: fits) }
            if let line = answer.line { return index[line].map { fits(item.lines[$0]) } ?? false }
            return item.lines.contains(where: fits)
        }
    }

    static func score(_ questions: [Question], _ reference: Reference, _ ask: (Question) -> [Answer]) -> [Kind: Score] {
        var scores: [Kind: Score] = [:]
        for question in questions {
            let top = ask(question).prefix(10)
            var score = scores[question.kind] ?? Score()
            score.asked += 1
            if top.contains(where: { $0.item == question.item }) { score.itemFound += 1 }
            if top.contains(where: { $0.item == question.item && ($0.line == question.line || ($0.item.hasPrefix("d:") && $0.line != nil)) }) {
                score.lineFound += 1
            }
            score.shown += top.count
            let wrong = top.filter { !reference.isRelevant($0, question) }
            score.irrelevant += wrong.count
            score.misleading += wrong.filter { !$0.marked }.count
            scores[question.kind] = score
        }
        return scores
    }

    // MARK: Measuring

    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let code = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return code == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// What the calling thread worked, without what it waited. Only for work that stays on it.
    static func processorMilliseconds(_ work: () -> Void) -> Double {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        work()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
    }

    static func milliseconds(_ work: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    /// Every query as it is typed, one letter at a time.
    static func typing(_ questions: [Question], _ ask: (String) -> Void) -> [Double] {
        var times: [Double] = []
        for question in questions {
            var typed = ""
            for character in question.typed {
                typed.append(character)
                times.append(milliseconds { ask(typed) })
            }
        }
        return times.sorted()
    }

    private static func row(_ name: String, _ scores: [Kind: Score]) {
        func percent(_ part: Int, _ whole: Int) -> String {
            whole == 0 ? "  n/a" : String(format: "%4.0f%%", 100 * Double(part) / Double(whole))
        }
        for kind in Kind.allCases {
            guard let score = scores[kind] else { continue }
            print("  \(name.padding(toLength: 12, withPad: " ", startingAt: 0)) \(kind.rawValue.padding(toLength: 22, withPad: " ", startingAt: 0)) item \(percent(score.itemFound, score.asked))   line \(percent(score.lineFound, score.asked))   irrelevant in top ten \(percent(score.irrelevant, score.shown)), unmarked \(percent(score.misleading, score.shown))  (n=\(score.asked))")
        }
    }

    private static func row(_ name: String, _ times: [Double]) {
        guard !times.isEmpty else { return }
        func at(_ share: Double) -> String { String(format: "%.1f", times[min(times.count - 1, Int(Double(times.count) * share))]) }
        print("  \(name.padding(toLength: 12, withPad: " ", startingAt: 0)) per keystroke: median \(at(0.5)) ms, 95th \(at(0.95)) ms, slowest \(at(1)) ms  (n=\(times.count))")
    }

    static func run(sizes: [Int]) {
        for size in sizes.isEmpty ? [300, 10_000, 100_000] : sizes {
            let sample = SearchSample(lines: size)
            let reference = Reference(sample)
            let questions = questions(sample, each: 60)
            print("\n\(size) lines, \(sample.items.count) items")

            var core = SearchCore()
            var before = footprint()
            let build = milliseconds { for item in sample.items { core.upsert(item) } }
            print(String(format: "  index        built in %.0f ms, %.0f MB, %d different words", build, footprint() - before, core.wordTotal))
            var fts: FTS?
            before = footprint()
            let ftsBuild = milliseconds { fts = try? FTS(sample.items) }
            print(String(format: "  sqlite fts5  built in %.0f ms, %.0f MB", ftsBuild, footprint() - before))

            // The old search is slow at the largest size, so it gets fewer questions.
            let few = size > 20_000 ? 12 : 60
            let forBefore = Kind.allCases.flatMap { kind in questions.filter { $0.kind == kind }.prefix(few) }
            row("before", score(forBefore, reference) { Self.before($0.typed, sample.items) })
            row("sqlite fts5", score(questions, reference) { fts?.search($0.typed, phrase: $0.kind == .phrase) ?? [] })
            let new = { (question: Question) -> [Answer] in
                let typed = question.kind == .phrase ? "\"\(question.typed)\"" : question.typed
                return core.search(SearchQuery(typed)).hits.map { Answer(item: $0.item, line: $0.line, marked: $0.near || $0.reach != .line) }
            }
            row("index", score(questions, reference, new))

            let sampleQuestions = Kind.allCases.flatMap { kind in questions.filter { $0.kind == kind }.prefix(4) }
            let short = Kind.allCases.compactMap { kind in questions.first { $0.kind == kind } }
            row("before", typing(size > 20_000 ? short : sampleQuestions) { _ = Self.before($0, sample.items) })
            row("sqlite fts5", typing(sampleQuestions) { _ = fts?.search($0, phrase: false) })
            row("index", typing(sampleQuestions) { _ = core.search(SearchQuery($0)) })
            core = SearchCore()
            fflush(stdout)
        }
    }

    /// Every word of every line, typed on its own, has to find that line.
    /// Returns how many were tried and the ones that did not.
    static func everyWord(_ items: [SearchItem], in core: SearchCore) -> (tried: Int, missed: [String]) {
        var places: [String: Set<String>] = [:]
        var tried = 0
        for item in items {
            for line in item.lines {
                for word in line.text.split(whereSeparator: \.isWhitespace) {
                    tried += 1
                    // A dictation or Directory entry is one result.
                    places[String(word), default: []].insert(item.source == .meeting ? "\(item.key)/\(line.id)" : item.key)
                }
            }
        }
        var missed: [String] = []
        for (word, wanted) in places {
            let query = SearchQuery(word)
            // Punctuation alone is not a word.
            if query.isEmpty, !word.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) { continue }
            let found = Set(core.search(query, limit: .max).hits.map { $0.source == .meeting ? $0.id : $0.item })
            if !wanted.isSubset(of: found) { missed.append(word) }
        }
        return (tried, missed)
    }
}
