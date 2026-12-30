import Foundation

/// A tool's name against the ordinary word that sounds like it ("ask cloud to
/// fix it"), in 150 made-up pairs read by macOS voices (scripts/sound_pairs_prepare.py):
/// `--selftest --bench sound-pairs [--split tuning|final] [--list 1]`.
/// What the model wrote and how it answered is kept, so a second run takes seconds.
@MainActor
enum SoundPairsBench {
    struct Written: Codable {
        var words: [String]
        var sure: [Float]
        var ms: Double
    }

    /// `--ordinary 300`: asks the real question about ordinary texts (scripts/ordinary_text_prepare.py),
    /// where every yes is a mistake unless somebody meant the tool.
    static func ordinary(_ model: AppModel, most: Int) async -> Int32 {
        var lines: [String] = []
        for source in ["meetings", "questions", "prompts"] {
            guard let text = try? String(contentsOf: Bench.root.appendingPathComponent("ordinary/\(source).txt"), encoding: .utf8) else {
                print("No texts. Run scripts/ordinary_text_prepare.py first.")
                return 1
            }
            lines += text.split(separator: "\n").enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
        }
        await model.loadPolishModel()
        guard model.models.polish == .ready else { return 1 }
        let finder = NameFinder(terms: OrdinarySample.directory, extra: OrdinarySample.around, often: OrdinarySample.often)
        var random = SearchSample.Random(state: 7)
        lines.shuffle(using: &random)
        var (words, asked, taken) = (0, 0, 0)
        for line in lines where asked < most {
            let said = WordTime.split(line)
            words += said.count
            for spot in NameChooser.spots(in: said, sure: Array(repeating: 0.95, count: said.count), finder: finder) where spot.isBold {
                asked += 1
                guard let lean = await NameJudge.lean(spot, words: said, cleaner: model.cleaner, within: 10), NameJudge.isTerm(spot, lean: lean) else { continue }
                taken += 1
                print(String(format: "   %.1f  %@ => %@: ", lean, spot.heard, spot.text) + line.prefix(160))
            }
        }
        print("ordinary texts: \(asked) questions about names said all the time in \(words) words, \(taken) times the name was put in, "
            + String(format: "%.2f per 10,000 words", 10_000 * Double(taken) / Double(max(1, words))))
        return 0
    }

    static func run(_ model: AppModel, split: String) async -> Int32 {
        let manifest = Bench.root.appendingPathComponent("sound-pairs/manifest.json")
        guard let clips = try? Bench.clips(manifest, split: split), !clips.isEmpty else {
            print("No clips. Run scripts/sound_pairs_prepare.py first.")
            return 1
        }
        let cache = manifest.deletingLastPathComponent().appendingPathComponent("cache")
        func cached<Value: Codable>(_ name: String, _ make: () async throws -> Value) async throws -> Value {
            let file = cache.appendingPathComponent(name + ".json")
            if let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(Value.self, from: data) { return value }
            let value = try await make()
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: file)
            return value
        }
        var isLoaded = false
        func cleaner() async throws -> Cleaner {
            if !isLoaded { await model.loadPolishModel() }
            guard model.models.polish == .ready else { throw SottoError.modelNotReady }
            isLoaded = true
            return model.cleaner
        }
        let names = Set(clips.compactMap { $0.terms?.first })
        let known = Set(OrdinarySample.directory.map(\.text))
        let terms = OrdinarySample.directory + names.subtracting(known).sorted().map { VocabularyTerm(text: $0, kind: .software) }
        var transcriber: Transcriber?
        var written: [String: Written] = [:]
        do {
            for clip in clips {
                written[clip.id] = try await cached(clip.id + "-heard") {
                    if transcriber == nil {
                        transcriber = Transcriber()
                        try await transcriber!.use(.ultra) { _ in }
                    }
                    let samples = try Bench.samples(clip, manifest)
                    let started = ContinuousClock.now
                    let heard = try await transcriber!.hear(samples, names: NameFinder(terms: []))
                    return Written(words: heard.originalWords, sure: heard.sure, ms: (ContinuousClock.now - started) / .milliseconds(1))
                }
            }
            for (title, often) in [("as in mail and prose", Set<String>()), ("in AI apps, editors and terminals", Set(names.map(VocabularyText.key)))] {
                let finder = NameFinder(terms: terms, often: often)
                var (right, asHeard, changed, asked, times) = (0, 0, 0, 0, [Double]())
                let (meant, plain) = (clips.filter { $0.set == "name" }, clips.filter { $0.set == "word" })
                for clip in meant + plain {
                    let heard = written[clip.id]!
                    var chosen: [NameChooser.Spot] = []
                    var ms = 0.0
                    for spot in NameChooser.spots(in: heard.words, sure: heard.sure, finder: finder) {
                        var isTerm = spot.chance >= NameChooser.clear
                        var lean = 0.0
                        if !isTerm {
                            asked += 1
                            let answer = try await cached("\(clip.id)-\(spot.isBold ? "pair" : "today")-\(spot.words.lowerBound)-\(spot.words.count)-\(spot.term.key)") {
                                let cleaner = try await cleaner()
                                let started = ContinuousClock.now
                                let lean = await NameJudge.lean(spot, words: heard.words, cleaner: cleaner, within: 10) ?? 0
                                return [lean, (ContinuousClock.now - started) / .milliseconds(1)]
                            }
                            (lean, ms) = (answer[0], ms + answer[1])
                            isTerm = NameJudge.isTerm(spot, lean: lean)
                        }
                        if isTerm { chosen.append(spot) }
                        if SelfTest.argument(after: "--list") != nil, !often.isEmpty {
                            print(String(format: "   %@ %@ chance %.2f sound %.2f lean %.1f  %@  [%@ => %@]", clip.set == "name" ? "NAME" : "word", isTerm ? "yes" : "no ",
                                spot.chance, spot.likeness, lean, heard.words.joined(separator: " "), spot.heard, spot.term.text))
                        }
                    }
                    let text = VocabularyText.apply(terms, to: NameChooser.apply(chosen, to: heard.words))
                    times.append(ms)
                    let name = clip.terms![0]
                    if clip.set == "name" {
                        if WordTime.split(text).contains(where: { $0.trimmingCharacters(in: .punctuationCharacters) == name }) { right += 1 }
                        if WordTime.split(VocabularyText.apply(terms, to: heard.words.joined(separator: " "))).contains(where: { $0.trimmingCharacters(in: .punctuationCharacters) == name }) { asHeard += 1 }
                    } else if !chosen.isEmpty {
                        changed += 1
                        print("   changed: \(heard.words.joined(separator: " "))  =>  \(text)")
                    }
                }
                let spent = times.filter { $0 > 0 }.sorted()
                print("\(title), \(split): names right \(right) of \(meant.count) (\(asHeard) by the speech model), ordinary sentences changed \(changed) of \(plain.count), "
                    + String(format: "%.2f questions a dictation, %.0f ms where one is asked (slowest tenth %.0f)", Double(asked) / Double(clips.count),
                        spent.isEmpty ? 0 : spent[spent.count / 2], spent.isEmpty ? 0 : spent[spent.count * 9 / 10]))
            }
        } catch {
            print("stopped: \(error)")
            return 1
        }
        return 0
    }
}
