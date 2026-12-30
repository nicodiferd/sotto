import Foundation

/// Runs everything that changes words by rule over ordinary English, where
/// nearly every change is a mistake: `--selftest --bench ordinary [--half read|count]
/// [--place prose|agents|code] [--list 40]`. Text only, so it takes seconds.
/// Fetch the texts with scripts/ordinary_text_prepare.py.
///
/// Read the changes of the half called "read"; "count" is for the number.
enum OrdinaryBench {
    enum Mode: String, CaseIterable {
        case prose, agents, code
        var kind: AppKind { self == .prose ? .mail : self == .agents ? .assistant : .terminal }
    }

    struct Change: Hashable {
        /// Which rule: "names", "forms" or "spellings".
        var step: String
        var from: String
        var to: String
    }

    /// The words with Directory words put in, which is the same everywhere.
    /// Those the cleanup model would be asked about stay as they are.
    static func named(_ text: String, sure: [Float], _ finder: NameFinder) -> (text: String, changes: [Change], asked: Int) {
        let words = WordTime.split(text)
        let spots = NameChooser.spots(in: words, sure: sure, finder: finder)
        let clear = spots.filter { $0.chance >= NameChooser.clear }
        let changes = clear.map { Change(step: "names", from: words[$0.words].joined(separator: " "), to: $0.text) }
        return (NameChooser.apply(clear, to: words), changes, spots.count - clear.count)
    }

    /// Then spoken forms and spellings, which depend on the app in front.
    static func typed(_ named: String, _ mode: Mode, _ terms: [VocabularyTerm], _ project: ProjectWords) -> (text: String, changes: [Change]) {
        let spoken = SpokenForms.apply(named, place: SpokenFormsStep.place(mode.kind)).text
        let spelled = DirectoryStep.spelled(spoken, terms, mode == .prose ? nil : project).text
        return (spelled, differences(named, spoken).map { Change(step: "forms", from: $0, to: $1) }
            + differences(spoken, spelled).map { Change(step: "spellings", from: $0, to: $1) })
    }

    /// Stretches of words that are not the same, with a word on each side.
    static func differences(_ a: String, _ b: String) -> [(String, String)] {
        guard a != b else { return [] }
        let (x, y) = (a.split(separator: " ", omittingEmptySubsequences: false).map(String.init), b.split(separator: " ", omittingEmptySubsequences: false).map(String.init))
        var (i, j) = (0, 0)
        var found: [(String, String)] = []
        while i < x.count || j < y.count {
            if i < x.count, j < y.count, x[i] == y[j] {
                i += 1
                j += 1
                continue
            }
            // The nearest place where both go on alike for two words.
            var best = (x.count, y.count)
            search: for sum in 1...max(1, x.count - i + y.count - j) {
                for di in 0...sum where i + di <= x.count && j + sum - di <= y.count {
                    let (p, q) = (i + di, j + sum - di)
                    if p == x.count && q == y.count || p < x.count && q < y.count && x[p] == y[q] && (p + 1 >= x.count || q + 1 >= y.count || x[p + 1] == y[q + 1]) {
                        best = (p, q)
                        break search
                    }
                }
            }
            func piece(_ words: [String], _ from: Int, _ to: Int) -> String { words[max(0, from - 1)..<min(words.count, to + 1)].joined(separator: " ") }
            found.append((piece(x, i, best.0), piece(y, j, best.1)))
            (i, j) = best
        }
        return found
    }

    /// How sure the speech model was of words it got right, as in the dictation
    /// clips: mostly very, sometimes hardly. The same text always gets the same.
    static func sureness(_ count: Int, _ random: inout SearchSample.Random) -> [Float] {
        (0..<count).map { _ in
            switch Int.random(in: 0..<100, using: &random) {
            case ..<62: return 0.99
            case ..<80: return 0.95
            case ..<91: return 0.85
            case ..<97: return 0.7
            default: return 0.5
            }
        }
    }

    /// Names of a project and on the screen, put together from pieces.
    static func madeUpNames(_ count: Int) -> [String] {
        let first = ["Harbor", "Quill", "Meter", "Session", "Ledger", "Pump", "Segment", "Billing", "Vector", "Token", "Render", "Orbit", "Cinder", "Marlow",
            "Tamsin", "Zephra", "Kestrel", "Brindle", "Norwick", "Aldous"]
        let second = ["Controller", "Store", "Writer", "Kit", "Finder", "Queue", "Sync", "Panel", "Hub", "Forge", "Loader", "View", "Cache", "Gate"]
        return (0..<count).map { first[$0 % first.count] + second[($0 * 3 + $0 / first.count) % second.count] }
    }

    /// `--bench names-speed`: how long looking for Directory words takes per dictation,
    /// with 235 of them, 80 words of a project and 40 names on the screen. About ten seconds.
    @MainActor static func speed() -> Int32 {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/sotto-eval/ordinary/prompts.txt")
        guard let text = try? String(contentsOf: folder, encoding: .utf8) else {
            print("No texts. Run scripts/ordinary_text_prepare.py first.")
            return 1
        }
        let words = Array(WordTime.split(text).prefix(6_000))
        let clock = ContinuousClock()
        var finder = NameFinder(terms: [])
        let (terms, extra) = (OrdinarySample.directory, madeUpNames(120))
        let made = clock.measure { finder = NameFinder(terms: terms, extra: extra) }
        let read = clock.measure { _ = finder.places(in: ["one"], floor: 0.55) }
        print(String(format: "%d words to look for. Naming them %.2f ms, reading them the first time %.1f ms", finder.entries.count, made / .milliseconds(1), read / .milliseconds(1)))
        for count in [5, 15, 40, 150, 500] {
            var times: [Double] = []
            var compared = 0
            for start in stride(from: 0, to: words.count - count, by: count).prefix(count > 100 ? 9 : 40) {
                let said = Array(words[start..<start + count])
                times.append(clock.measure { _ = NameChooser.spots(in: said, sure: Array(repeating: 0.8, count: count), finder: finder) } / .milliseconds(1))
                compared += finder.search(in: said, floor: 0.55).compared
            }
            times.sort()
            print(String(format: "%d words: %.1f ms median, %.1f slowest, %d comparisons a word", count, times[times.count / 2], times.last!, compared / count / times.count))
        }
        return 0
    }

    @MainActor static func run(_ arguments: [String]) -> Int32 {
        func argument(_ flag: String) -> String? { arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/sotto-eval/ordinary")
        let remainder = argument("--half") == "count" ? 1 : 0
        let modes = argument("--place").flatMap(Mode.init(rawValue:)).map { [$0] } ?? Mode.allCases
        let most = argument("--list").flatMap(Int.init) ?? 0
        let terms = OrdinarySample.directory
        let project = OrdinarySample.project
        let finder = NameFinder(terms: terms, extra: OrdinarySample.around)
        // Where tools are what is talked about, the ones said all the time are asked about more boldly.
        let bold = NameFinder(terms: terms, extra: OrdinarySample.around, often: OrdinarySample.often)
        print("Directory \(terms.count) words, \(finder.entries.count - terms.count) more from the project and the screen")
        struct Count {
            var changes: [Change: Int] = [:]
            var words: [String: Int] = [:]
            var bySource: [String: Int] = [:]
            var asked = 0
        }
        var counts = Array(repeating: Array(repeating: Count(), count: modes.count), count: 10)
        for source in (argument("--set") ?? "meetings,heard,questions,prompts").split(separator: ",").map(String.init) {
            guard let text = try? String(contentsOf: folder.appendingPathComponent(source + ".txt"), encoding: .utf8) else {
                print("No texts. Run scripts/ordinary_text_prepare.py first.")
                return 1
            }
            let step = argument("--every").flatMap(Int.init) ?? 1
            let lines = text.split(separator: "\n").enumerated().filter { $0.offset % 2 == remainder && $0.offset / 2 % step == 0 }.map { String($0.element) }
            // Side by side on several cores: the texts do not depend on each other.
            let lock = NSLock()
            let parts = counts.count
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                var random = SearchSample.Random(state: UInt64(part + 1))
                var mine = lock.withLock { counts[part] }
                for index in stride(from: part, to: lines.count, by: parts) {
                    let count = WordTime.split(lines[index]).count
                    let sure = sureness(count, &random)
                    let named = named(lines[index], sure: sure, finder)
                    let more = Self.named(lines[index], sure: sure, bold).asked
                    for (place, mode) in modes.enumerated() {
                        let changes = named.changes + typed(named.text, mode, terms, project).changes
                        for change in changes { mine[place].changes[change, default: 0] += 1 }
                        mine[place].words[source, default: 0] += count
                        mine[place].bySource[source, default: 0] += changes.count
                        mine[place].asked += mode == .prose ? named.asked : more
                    }
                }
                lock.withLock { counts[part] = mine }
            }
        }
        for (place, mode) in modes.enumerated() {
            let sum = counts.map { $0[place] }.reduce(into: Count()) { sum, one in
                sum.changes.merge(one.changes) { $0 + $1 }
                sum.words.merge(one.words) { $0 + $1 }
                sum.bySource.merge(one.bySource) { $0 + $1 }
                sum.asked += one.asked
            }
            func rate(_ count: Int, _ words: Int) -> String { String(format: "%.2f", 10_000 * Double(count) / Double(max(1, words))) }
            let words = sum.words.values.reduce(0, +)
            let steps = Dictionary(grouping: sum.changes, by: \.key.step).mapValues { $0.reduce(0) { $0 + $1.value } }
            print("\(mode.rawValue): \(rate(sum.bySource.values.reduce(0, +), words)) changes per 10,000 of \(words) words ("
                + sum.words.sorted { $0.key < $1.key }.map { "\($0.key) \(rate(sum.bySource[$0.key] ?? 0, $0.value))" }.joined(separator: ", ") + ")")
            print("   by step: " + steps.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + "; questions \(rate(sum.asked, words)) per 10,000")
            for (change, count) in sum.changes.sorted(by: { ($0.value, $1.key.from) > ($1.value, $0.key.from) }).prefix(most) {
                print("   \(count)x \(change.step): \(change.from)  =>  \(change.to.replacingOccurrences(of: "\n", with: "\u{23CE}"))")
            }
        }
        return 0
    }
}
