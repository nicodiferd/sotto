import Foundation

/// Compares versions of one step on the same clips: runs them, remembers what
/// is slow, and says whether a difference could be chance. A lane brings the
/// clips, the variants and the scores. Public or made-up data only.
///
/// A manifest is a JSON list of `Clip` in `~/Library/Caches/sotto-eval/<name>`.
@MainActor
enum Bench {
    struct Clip: Codable {
        var id: String
        /// Which part of the data it is from, for example "names" or "quiet".
        var set: String?
        /// "tuning" while changing things, "final" for a number that is reported.
        var split: String?
        /// Next to the manifest, any format macOS reads.
        var audio: String?
        /// What goes into a text step.
        var given: String?
        var wanted: String?
        var terms: [String]?
    }

    /// One version of the step. `name` is also the name of its cache: change
    /// it whenever something that decides the output changes.
    struct Variant {
        let name: String
        let run: (Clip) async throws -> String
    }

    struct Outcome: Codable {
        var output: String
        var ms: Double
    }

    /// So many wrong of so many: words, names, clips. Lower is better.
    struct Tally: Codable, Equatable {
        var wrong: Double
        var of: Double
    }

    struct Row: Codable, Equatable {
        var score: String
        var variant: String
        var clips: Int
        /// Percent wrong, over all clips together.
        var percent: Double
        /// Against the first variant, in points, with where 95 of 100 resamplings fall.
        var difference: Double?
        var low: Double?
        var high: Double?
        /// The interval leaves out zero.
        var isSure: Bool?
    }

    struct Report: Codable {
        var bench: String
        var version: String
        var build: String
        var date: Date
        var rows: [Row]
        /// Median and 9 of 10, in milliseconds, when it was really run.
        var ms: [String: [Double]]
    }

    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/sotto-eval", isDirectory: true)

    static func clips(_ manifest: URL, split: String? = nil) throws -> [Clip] {
        try JSONDecoder().decode([Clip].self, from: Data(contentsOf: manifest)).filter { split == nil || $0.split == split }
    }

    /// 16 kHz mono, whatever the file is.
    static func samples(_ clip: Clip, _ manifest: URL) throws -> [Float] {
        guard let audio = clip.audio else { throw SottoError.message("clip \(clip.id) has no audio") }
        return try SelfTest.loadAudio(manifest.deletingLastPathComponent().appendingPathComponent(audio))
    }

    /// Runs every variant on every clip, the first variant being the one the
    /// others are held against, prints a table and saves it as JSON.
    @discardableResult
    static func run(
        _ bench: String, clips: [Clip], variants: [Variant], root: URL? = nil, score: (Clip, String) -> [String: Tally]
    ) async -> Report {
        let root = root ?? Self.root
        var tallies: [String: [String: [Tally?]]] = [:]
        var times: [String: [Double]] = [:]
        for variant in variants {
            let cache = root.appendingPathComponent("cache/\(safe(bench))/\(safe(variant.name))", isDirectory: true)
            try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            var fresh: [Double] = []
            for (index, clip) in clips.enumerated() {
                let file = cache.appendingPathComponent(safe(clip.id) + ".json")
                var outcome = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Outcome.self, from: $0) }
                if outcome == nil {
                    let start = Date()
                    do {
                        let output = try await variant.run(clip)
                        let new = Outcome(output: output, ms: Date().timeIntervalSince(start) * 1_000)
                        try? JSONEncoder().encode(new).write(to: file, options: .atomic)
                        fresh.append(new.ms)
                        outcome = new
                    } catch {
                        print("\(variant.name) failed on \(clip.id): \(error.localizedDescription)")
                    }
                }
                guard let outcome else { continue }
                for (name, tally) in score(clip, outcome.output) {
                    tallies[name, default: [:]][variant.name, default: Array(repeating: nil, count: clips.count)][index] = tally
                }
            }
            fresh.sort()
            if !fresh.isEmpty { times[variant.name] = [fresh[fresh.count / 2], fresh[min(fresh.count - 1, fresh.count * 9 / 10)]] }
        }

        var rows: [Row] = []
        for (name, byVariant) in tallies.sorted(by: { $0.key < $1.key }) {
            let base = variants.first.flatMap { byVariant[$0.name] } ?? []
            for (place, variant) in variants.enumerated() {
                guard let own = byVariant[variant.name] else { continue }
                let known = own.compactMap { $0 }
                var row = Row(score: name, variant: variant.name, clips: known.count, percent: percent(known))
                if place > 0 {
                    // Only clips both have, or a failed one would count as a difference.
                    let pairs = zip(base, own).compactMap { a, b in a.flatMap { a in b.map { (a, $0) } } }
                    if !pairs.isEmpty {
                        let (difference, low, high) = compare(pairs)
                        (row.difference, row.low, row.high, row.isSure) = (difference, low, high, low > 0 || high < 0)
                    }
                }
                rows.append(row)
            }
        }
        #if DEBUG
        let build = "Debug"
        #else
        let build = "Release"
        #endif
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let report = Report(bench: bench, version: version, build: build, date: Date(), rows: rows, ms: times)
        show(report)
        save(report, in: root.appendingPathComponent("results", isDirectory: true))
        return report
    }

    private static func percent(_ tallies: [Tally]) -> Double {
        let of = tallies.reduce(0) { $0 + $1.of }
        return of == 0 ? 0 : tallies.reduce(0) { $0 + $1.wrong } / of * 100
    }

    /// The difference in points, and the middle 95% of it over 2,000 draws of
    /// the same number of clips. Both sides always get the same clips, and the
    /// seed is fixed, so the same results give the same interval.
    static func compare(_ pairs: [(Tally, Tally)], draws: Int = 2_000) -> (difference: Double, low: Double, high: Double) {
        func difference(_ pairs: [(Tally, Tally)]) -> Double { percent(pairs.map(\.1)) - percent(pairs.map(\.0)) }
        var random = SearchSample.Random(state: 7)
        let drawn = (0..<draws).map { _ in
            difference((0..<pairs.count).map { _ in pairs[Int.random(in: 0..<pairs.count, using: &random)] })
        }.sorted()
        return (difference(pairs), drawn[draws * 25 / 1_000], drawn[draws * 975 / 1_000 - 1])
    }

    private static func show(_ report: Report) {
        func pad(_ text: String, _ width: Int) -> String { text.count >= width ? text + " " : text.padding(toLength: width, withPad: " ", startingAt: 0) }
        print("\n\(report.bench), \(report.version) \(report.build)")
        print(pad("score", 20) + pad("variant", 24) + pad("clips", 8) + pad("wrong", 9) + "against the first")
        for row in report.rows {
            var line = pad(row.score, 20) + pad(row.variant, 24) + pad("\(row.clips)", 8) + pad(String(format: "%.2f%%", row.percent), 9)
            if let difference = row.difference, let low = row.low, let high = row.high {
                line += String(format: "%+.2f points (%+.2f to %+.2f)%@", difference, low, high, row.isSure == true ? "" : ", could be chance")
            }
            print(line)
        }
        for (variant, ms) in report.ms.sorted(by: { $0.key < $1.key }) {
            print(pad("time", 20) + pad(variant, 24) + String(format: "median %.0f ms, 9 of 10 under %.0f ms", ms[0], ms[1]))
        }
    }

    private static func save(_ report: Report, in folder: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let stamp = Int(report.date.timeIntervalSince1970)
        let file = folder.appendingPathComponent("\(safe(report.bench))-\(stamp).json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(report).write(to: file, options: .atomic)
            print("saved: \(file.path)")
        } catch {
            print("could not save the results: \(error.localizedDescription)")
        }
    }

    private static func safe(_ name: String) -> String {
        String(name.map { $0.isLetter || $0.isNumber || "-_.".contains($0) ? $0 : "_" })
    }

    // MARK: Checks

    static func checks(_ check: SafetyTests.Check) async {
        let root = Paths.root.appendingPathComponent("bench", isDirectory: true)
        let clips = (0..<200).map { Clip(id: "c\($0)", given: "word \($0)", wanted: "word \($0)") }
        var runs = 0
        func variant(_ name: String, wrongEvery: Int) -> Variant {
            Variant(name: name) { clip in
                runs += 1
                return Int(clip.id.dropFirst())! % wrongEvery == 0 ? "" : clip.given!
            }
        }
        let variants = [variant("old", wrongEvery: 4), variant("new", wrongEvery: 20), variant("same", wrongEvery: 4)]
        func score(_ clip: Clip, _ output: String) -> [String: Tally] { ["clips": Tally(wrong: output == clip.wanted ? 0 : 1, of: 1)] }
        let first = await run("self test", clips: clips, variants: variants, root: root, score: score)
        let ran = runs
        let second = await run("self test", clips: clips, variants: variants, root: root, score: score)
        check("a bench finds a real difference and no other",
            first.rows.map(\.percent) == [25, 5, 25] && first.rows[1].isSure == true && first.rows[1].difference == -20 && first.rows[2].isSure == false,
            "\(first.rows.map(\.percent))")
        check("a second run comes from the cache and says the same", ran == 600 && runs == 600 && first.rows == second.rows, "\(runs) runs")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("results").path)) ?? []
        check("results are saved", !files.isEmpty, "")
    }
}
