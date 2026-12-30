import FluidAudio
import Foundation

/// What went right and wrong in one clip, and the table over all of them.
struct DictationScore {
    let clip: DictationBench.Clip
    /// What the speech model wrote.
    let heard: String
    /// What would be delivered.
    let text: String
    let milliseconds: Double
    let words: Int
    let errors: Int
    /// Entities by type: the value is there in any form, and written as it should be.
    let entities: [(type: String, found: Bool, written: Bool)]
    let terms: Int
    let termsRight: Int
    /// Directory words that a later step put where they were not said.
    let wrongSwaps: Int
    let swearing: Int
    let swearingKept: Int

    var isWrong: Bool { errors > 0 || termsRight < terms || wrongSwaps > 0 || entities.contains { !$0.written } }

    init(clip: DictationBench.Clip, heard: String, text: String, directory: [String], milliseconds: Double) {
        self.clip = clip
        self.heard = heard
        self.text = text
        self.milliseconds = milliseconds
        let mine = Self.words(text)
        let wanted = [clip.text, clip.spoken].compactMap { $0 }.map(Self.words)
        let distances = wanted.map { Self.distance($0, mine) }
        let best = distances.indices.min { distances[$0] < distances[$1] } ?? 0
        words = wanted[best].count
        errors = distances[best]
        let squeezed = [Self.squeezed(text), Self.squeezed(Self.normalizer.normalizeSentence(text))]
        entities = (clip.entities ?? []).map { entity in
            let ways = [entity.canonical, entity.acoustic, Self.normalizer.normalizeSentence(entity.acoustic)].map(Self.squeezed)
            let found = ways.contains { way in squeezed.contains { $0.contains(way) } }
            let written: Bool
            switch entity.type {
            case "postal_address", "date", "phone_number", "phone_extension", "person_or_team_name", "domain_term", "measurement":
                // "42 kilograms" is as good as "42 kg".
                written = found && (entity.acoustic.rangeOfCharacter(from: .decimalDigits) == nil || text.rangeOfCharacter(from: .decimalDigits) != nil)
            case "time":
                // "2:40 to 3:40 pm Central" for "2:40-3:40 PM CT": the clock times have to be there.
                let times = entity.canonical.split(whereSeparator: { !$0.isNumber && $0 != ":" }).map(String.init)
                written = times.allSatisfy { time in
                    Self.count(time, in: text, exact: true) > 0 || time.hasSuffix(":00") && Self.count(String(time.dropLast(3)), in: text, exact: true) > 0
                }
            default:
                let plain = text.replacingOccurrences(of: #"(?<=\d),(?=\d{3})"#, with: "", options: .regularExpression)
                written = Self.count(entity.canonical, in: plain, exact: Self.exactTypes.contains(entity.type)) > 0
            }
            return (entity.type, found, written)
        }
        terms = clip.terms?.count ?? 0
        termsRight = (clip.terms ?? []).filter { Self.count($0, in: text, exact: true) > 0 }.count
        wrongSwaps = directory.reduce(0) { sum, term in
            let now = Self.count(term, in: text, exact: true)
            guard now > 0 else { return sum }
            return sum + max(0, now - max(Self.count(term, in: clip.text, exact: false), Self.count(term, in: heard, exact: false)))
        }
        let swore = Self.matches(Self.swearWords, in: clip.set == "swearing" ? clip.text : "")
        swearing = swore
        swearingKept = min(swore, Self.matches(Self.swearWords, in: text))
    }

    private static let exactTypes: Set<String> = ["command", "cli_flag", "file_path", "environment_variable", "code_symbol"]
    private static let swearWords = try! NSRegularExpression(
        pattern: #"\b(?:bat|bull)?(?:fuck|shit|bitch|asshole|damn|goddamn|hell|piss|crap|dick|bloody|ass|screwed)\w*"#, options: [.caseInsensitive])
    static let normalizer = TextNormalizer()

    private static func matches(_ pattern: NSRegularExpression, in text: String) -> Int {
        pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    /// Only letters and digits.
    static func squeezed(_ text: String) -> String {
        String(text.lowercased().replacingOccurrences(of: "%", with: "percent").filter { $0.isLetter || $0.isNumber })
    }

    /// How often `term` stands in `text` as a whole word.
    static func count(_ term: String, in text: String, exact: Bool) -> Int {
        guard !term.isEmpty else { return 0 }
        var count = 0
        var from = text.startIndex
        while let range = text.range(of: term, options: exact ? [] : [.caseInsensitive], range: from..<text.endIndex) {
            let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : " "
            let after = range.upperBound < text.endIndex ? text[range.upperBound] : " "
            func isInside(_ letter: Character) -> Bool { letter.isLetter || letter.isNumber }
            if !isInside(before) && !isInside(after) { count += 1 }
            from = range.upperBound
        }
        return count
    }

    private static let fillers: Set<String> = ["uh", "um", "mm", "hmm", "mhm", "uhm", "mmhmm", "erm", "er", "ah"]

    /// Words as they are compared: numbers in digits, no case, marks or fillers.
    static func words(_ text: String) -> [String] {
        let plain = normalizer.normalizeSentence(text).lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "%", with: " percent ").replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "mm-hmm", with: " ")
            .replacingOccurrences(of: #"(?<=\d),(?=\d{3})"#, with: "", options: .regularExpression)
        return plain.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !fillers.contains($0) }
            .map { $0 == "ok" ? "okay" : $0 }
    }

    static func distance(_ a: [String], _ b: [String]) -> Int {
        var previous = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var current = [i + 1]
            for (j, y) in b.enumerated() { current.append(min(previous[j] + (x == y ? 0 : 1), previous[j + 1] + 1, current[j] + 1)) }
            previous = current
        }
        return previous[b.count]
    }

    // MARK: Table

    @MainActor static func table(_ results: [(name: String, rows: [String: DictationScore])], clips: [DictationBench.Clip]) {
        func percent(_ part: Int, _ all: Int) -> String { all == 0 ? "-" : String(format: "%.1f%%", 100 * Double(part) / Double(all)) }
        var lines: [[String]] = [[""] + results.map(\.name)]
        func add(_ title: String, _ cell: ([DictationScore]) -> String) { lines.append([title] + results.map { cell(Array($0.rows.values)) }) }
        let sets = clips.map(\.set).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        func wrong(_ rows: [DictationScore]) -> String { percent(rows.reduce(0) { $0 + $1.errors }, rows.reduce(0) { $0 + $1.words }) }
        let spoken = sets.filter { $0 != "silence" }
        add("word error, all") { rows in wrong(rows.filter { $0.clip.set != "silence" }) }
        // Every set counts the same, so the long clips of one set do not decide.
        add("word error, mean of sets") { rows in
            let rates = spoken.map { set -> Double in
                let mine = rows.filter { $0.clip.set == set }
                return Double(mine.reduce(0) { $0 + $1.errors }) / Double(max(1, mine.reduce(0) { $0 + $1.words }))
            }
            return String(format: "%.1f%%", 100 * rates.reduce(0, +) / Double(max(1, rates.count)))
        }
        for set in spoken { add("  \(set) (\(clips.filter { $0.set == set }.count))") { rows in wrong(rows.filter { $0.clip.set == set }) } }
        add("entities found") { rows in percent(rows.flatMap(\.entities).filter(\.found).count, rows.flatMap(\.entities).count) }
        add("entities written right") { rows in percent(rows.flatMap(\.entities).filter(\.written).count, rows.flatMap(\.entities).count) }
        if VoiceEvaluation.argument(after: "--types") != nil {
            for type in Set(clips.flatMap { $0.entities ?? [] }.map(\.type)).sorted() {
                add("  \(type)") { rows in
                    let mine = rows.flatMap(\.entities).filter { $0.type == type }
                    return "\(mine.filter(\.found).count)/\(mine.filter(\.written).count) of \(mine.count)"
                }
            }
        }
        add("Directory words right") { rows in "\(rows.reduce(0) { $0 + $1.termsRight }) of \(rows.reduce(0) { $0 + $1.terms })" }
        add("wrong swaps") { rows in
            let (bad, all) = (rows.reduce(0) { $0 + $1.wrongSwaps }, rows.reduce(0) { $0 + $1.words })
            return "\(bad) (\(String(format: "%.2f", 1000 * Double(bad) / Double(max(1, all)))) per 1,000)"
        }
        add("came back empty") { rows in "\(rows.filter { $0.clip.set != "silence" && $0.text.isEmpty }.count)" }
        add("words from silence") { rows in
            let quiet = rows.filter { $0.clip.set == "silence" }
            return "\(quiet.reduce(0) { $0 + $1.text.wordCount }) in \(quiet.filter { !$0.text.isEmpty }.count) of \(quiet.count)"
        }
        add("swear words kept") { rows in "\(rows.reduce(0) { $0 + $1.swearingKept }) of \(rows.reduce(0) { $0 + $1.swearing })" }
        add("milliseconds, median / slowest tenth") { rows in
            let times = rows.map(\.milliseconds).sorted()
            guard !times.isEmpty else { return "-" }
            return String(format: "%.0f / %.0f", times[times.count / 2], times[times.count * 9 / 10])
        }
        for line in lines {
            print(line[0].padding(toLength: 38, withPad: " ", startingAt: 0) + line.dropFirst().map {
                $0.padding(toLength: 22, withPad: " ", startingAt: 0) }.joined())
        }
        guard let first = results.first else { return }
        for other in results.dropFirst() {
            for set in ["all"] + (VoiceEvaluation.argument(after: "--by-set") == nil ? [] : spoken) {
                let ids = clips.filter { $0.set != "silence" && (set == "all" || $0.set == set) }.map(\.id)
                let pairs = ids.compactMap { id in first.rows[id].flatMap { a in other.rows[id].map { (a, $0) } } }
                if let line = paired(pairs) { print("\(other.name) against \(first.name), \(set): \(line)") }
            }
        }
        fflush(stdout)
    }

    /// The difference in word error with a 95% interval, by drawing the clips again 2,000 times.
    private static func paired(_ pairs: [(DictationScore, DictationScore)]) -> String? {
        guard pairs.contains(where: { $0.0.errors != $0.1.errors }) else { return nil }
        var seed: UInt64 = 7
        func next() -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(pairs.count))
        }
        func difference(_ picked: [Int]) -> Double {
            let (a, b, all) = picked.reduce(into: (0, 0, 0)) { sum, index in
                sum.0 += pairs[index].0.errors
                sum.1 += pairs[index].1.errors
                sum.2 += pairs[index].0.words
            }
            return 100 * Double(b - a) / Double(max(1, all))
        }
        let draws = (0..<2000).map { _ in difference(pairs.map { _ in next() }) }.sorted()
        return String(format: "%+.2f points (95%% between %+.2f and %+.2f), %d better, %d worse",
            difference(Array(pairs.indices)), draws[50], draws[1949],
            pairs.filter { $0.1.errors < $0.0.errors }.count, pairs.filter { $0.1.errors > $0.0.errors }.count)
    }
}
