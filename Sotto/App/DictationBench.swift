import Accelerate
import FluidAudio
import Foundation

/// How well dictations are heard, on public and made-up clips.
/// Developer command; see docs/dictation-evaluation.md.
///
///     Sotto --selftest --bench dictation --split tuning --variants v3+boost,ultra+boost [--set code,jargon] [--show 20]
///
/// A variant is a speech model and the steps after it, joined with "+":
/// `v3`, `ultra`, with `mel` (melChunkContext on), `nomel`, then `boost`
/// (3.0's dictionary step), `names` (4.0's), `judge` (4.0's with the cleanup
/// model asked about doubtful ones) and `forms` (spoken forms).
@MainActor
enum DictationBench {
    static let root = VoiceEvaluation.root.appendingPathComponent("dictation", isDirectory: true)

    struct Entity: Codable {
        var type: String
        var acoustic: String
        var canonical: String
    }

    struct Clip: Codable {
        var id: String
        var split: String
        var set: String
        var text: String
        var seconds: Double
        var spoken: String?
        var speaker: String?
        var language: String?
        var terms: [String]?
        var near: [String]?
        var entities: [Entity]?
        var app: String?
        var directory: String
    }

    struct Word: Codable {
        var text: String
        var note: String
    }

    struct Manifest: Codable {
        var clips: [Clip]
        var directories: [String: [Word]]
    }

    /// What the speech model wrote, kept between runs.
    struct Listened: Codable {
        var text: String
        var tokens: [TokenTiming]
        var lead: Int
        var milliseconds: Double
    }

    static func argument(_ flag: String) -> String? { VoiceEvaluation.argument(after: flag) }
    static func say(_ text: String) { VoiceEvaluation.say(text) }

    static func manifest() -> Manifest? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
            var all = try? JSONDecoder().decode(Manifest.self, from: data)
        else { return nil }
        let split = argument("--split") ?? "tuning"
        let sets = argument("--set").map { Set($0.split(separator: ",").map(String.init)) }
        all.clips = all.clips.filter { $0.split == split && (sets?.contains($0.set) ?? true) }
        return all
    }

    static func audio(_ clip: Clip) throws -> [Float] {
        try VoiceEvaluation.audio(root.appendingPathComponent("audio/\(clip.id).wav"))
    }

    static func cached<Value: Codable>(_ folder: String, _ name: String, _ make: () async throws -> Value) async throws -> Value {
        let file = root.appendingPathComponent("cache/\(folder)/\(name).json")
        if let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(Value.self, from: data) { return value }
        let value = try await make()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file)
        return value
    }

    // MARK: Models

    static func setup(_ parts: Set<String>) -> Transcriber.Setup {
        var setup = Transcriber.Setup()
        if parts.contains("ultra") {
            setup.version = .ultra
            setup.folder = VoiceEvaluation.root.appendingPathComponent("models/parakeet-ultra-coreml", isDirectory: true)
        }
        if parts.contains("mel") { setup.melChunkContext = true }
        if parts.contains("nomel") { setup.melChunkContext = false }
        return setup
    }

    /// Loads a model only when something is not in the cache yet.
    @MainActor final class Listener {
        let setup: Transcriber.Setup
        let name: String
        private var transcriber: Transcriber?

        private let raises: Bool

        init(_ parts: Set<String>) {
            setup = DictationBench.setup(parts)
            raises = parts.contains("gain")
            name = ["v3", "ultra", "mel", "nomel", "gain"].filter(parts.contains).joined(separator: "+")
        }

        func loaded() async throws -> Transcriber {
            if let transcriber { return transcriber }
            let fresh = Transcriber(setup: setup)
            try await fresh.prepare { _ in }
            // The first run compiles for the Neural Engine and does not count.
            _ = try await fresh.decode([Float](repeating: 0, count: 32_000))
            transcriber = fresh
            return fresh
        }

        func listen(_ clip: Clip) async throws -> Listened {
            try await DictationBench.cached(name, clip.id) {
                let model = try await self.loaded()
                var samples = try DictationBench.audio(clip)
                if self.raises { samples = HearStep.raised(samples) }
                let started = ContinuousClock.now
                var heard = try await model.decode(samples)
                // As the app does: a short clip that came back empty gets a second try.
                if heard.text.isEmpty, samples.count < AudioJournal.sampleRate * 6, HearStep.hasVoice(samples) {
                    heard = try await model.decode(samples, extraPadding: true)
                }
                return Listened(
                    text: heard.text, tokens: heard.tokens, lead: heard.lead,
                    milliseconds: (ContinuousClock.now - started) / .milliseconds(1))
            }
        }
    }

    /// `--bench tail`: does the last word survive the way recording ends?
    static func tail() async -> Int32 {
        guard let manifest = manifest() else { return 1 }
        let clips = manifest.clips.filter { ["jargon", "whisper", "talk", "accents"].contains($0.set) }
        do {
            let listener = Listener(Set((argument("--variants") ?? "ultra").split(separator: "+").map(String.init)))
            let model = try await listener.loaded()
            // The key comes up this long after the voice ends; before it, for a hasty release.
            let releases = [-0.1, 0, 0.1, 0.2, 0.3]
            var fixed = Array(repeating: 0, count: releases.count)
            var adaptive = fixed
            var waits = Array(repeating: 0.0, count: releases.count)
            var used = 0
            var random = SystemRandomNumberGenerator()
            for clip in clips {
                let samples = try audio(clip)
                let frames = stride(from: 0, to: samples.count - 319, by: 320).map { start in
                    (samples[start..<start + 320].reduce(0) { $0 + $1 * $1 } / 320).squareRoot()
                }
                let sorted = frames.sorted()
                guard let end = frames.lastIndex(where: { $0 > max(sorted[frames.count * 9 / 10] * 0.08, sorted[frames.count / 20] * 3) })
                    .map({ Double($0 + 1) * 0.02 }) else { continue }
                // Some clips stop with the voice: go on with their quietest half second.
                let quiet = stride(from: 0, to: max(1, samples.count - 8_000), by: 1_600).min { a, b in
                    samples[a..<min(samples.count, a + 8_000)].reduce(0) { $0 + abs($1) } < samples[b..<min(samples.count, b + 8_000)].reduce(0) { $0 + abs($1) }
                } ?? 0
                let long = samples + samples[quiet..<min(samples.count, quiet + 8_000)] + samples[quiet..<min(samples.count, quiet + 8_000)]
                let whole = DictationScore.words(try await listener.listen(clip).text)
                used += 1
                for (index, release) in releases.enumerated() {
                    func differs(_ seconds: Double) async throws -> Bool {
                        let cut = Array(long.prefix(Int(seconds * 16_000)))
                        return DictationScore.words(try await model.decode(cut).text).suffix(2) != whole.suffix(2)
                    }
                    // Sound arrives in buffers of 85 ms, so the newest part is not there yet when recording ends.
                    let phase = Double.random(in: 0..<0.085, using: &random)
                    func arrived(_ time: Double) -> Double { ((time - phase) / 0.085).rounded(.down) * 0.085 + phase }
                    if try await differs(arrived(end + release + 0.2)) { fixed[index] += 1 }
                    var time = end + release
                    while time < end + release + LastWord.most {
                        let last = arrived(time)
                        let levels = (0..<26).reversed().map { back -> Float in
                            let from = Int((last - Double(back + 1) * 0.085) * 16_000)
                            guard from >= 0, from + 1_360 <= long.count else { return 0 }
                            let rms = (long[from..<from + 1_360].reduce(0) { $0 + $1 * $1 } / 1_360).squareRoot()
                            return max(0, min(1, (20 * log10(max(rms, 0.000_01)) + 50) / 50))
                        }
                        if LastWord.isOver(levels) { break }
                        time += 0.02
                    }
                    waits[index] += time - end - release
                    if try await differs(arrived(time)) { adaptive[index] += 1 }
                }
            }
            for (index, release) in releases.enumerated() {
                say(String(format: "released %+.1f s after the voice: last words differ in %d of %d with 0.2 s, %d with the meter (waits %.2f s)",
                    release, fixed[index], used, adaptive[index], waits[index] / Double(used)))
            }
        } catch { say("\(error)"); return 1 }
        return 0
    }

    /// `--bench early`: a recording that grows, against one pass over all of it.
    static func early() async -> Int32 {
        guard let manifest = manifest() else { return 1 }
        let clips = manifest.clips.filter { ["talk", "code"].contains($0.set) && $0.seconds >= 10 }
        do {
            let model = try await Listener(Set((argument("--variants") ?? "ultra").split(separator: "+").map(String.init))).loaded()
            var (same, right, given, words, finishedWords) = (0, 0, 0, 0, 0)
            var (whole, last): ([Double], [Double]) = ([], [])
            for clip in clips {
                let samples = try audio(clip)
                let early = EarlyHearing(model)
                for end in stride(from: 16_000, to: samples.count, by: 16_000) { _ = await early.follow { Array(samples[..<end]) } }
                var started = ContinuousClock.now
                let final = try await early.hear(samples, names: nil).text
                last.append((ContinuousClock.now - started) / .milliseconds(1))
                started = .now
                let once = try await model.hear(samples).text
                whole.append((ContinuousClock.now - started) / .milliseconds(1))
                if final == once { same += 1 }
                let finished = await early.finished
                words += once.wordCount
                if !finished.isEmpty {
                    given += 1
                    if once.hasPrefix(finished) { right += 1; finishedWords += finished.wordCount }
                }
            }
            whole.sort()
            last.sort()
            say("same text as one pass: \(same) of \(clips.count)")
            say("finished sentences the final text begins with: \(right) of \(given), \(finishedWords) of \(words) words")
            say(String(format: "at the end, one pass: %.0f ms median, %.0f ms slowest tenth", whole[whole.count / 2], whole[whole.count * 9 / 10]))
            say(String(format: "at the end, followed: %.0f ms median, %.0f ms slowest tenth", last[last.count / 2], last[last.count * 9 / 10]))
        } catch { say("\(error)"); return 1 }
        return 0
    }

    /// `--bench stall`: how long the main thread is busy at a time while a ten
    /// minute dictation is followed, with a Directory of 1,000 words.
    static func stall(_ model: AppModel) async -> Int32 {
        guard let manifest = manifest() else { return 1 }
        var sound: [Float] = []
        for clip in manifest.clips.filter({ ["talk", "code"].contains($0.set) }) where sound.count < 16_000 * 600 { sound += (try? audio(clip)) ?? [] }
        await model.loadSpeechModel()
        model.settings.setOn(.earlyHearing, true)
        let microphone = HearingTests.GrowingMicrophone(Array(sound.prefix(16_000 * 600)), step: 1)
        guard model.models.speech == .ready, let desk = try? DictationTests.Desk(model, recorder: microphone) else { return 1 }
        let known = manifest.directories.values.flatMap { $0 }.map(\.text)
        desk.store.saveTerms((0..<1_000).map { VocabularyTerm(text: $0 < known.count ? known[$0] : "\(known[$0 % known.count]) \($0)") })
        // No sounds and no paused music on the Mac this runs on.
        model.settings.playSounds = false
        model.settings.pauseMediaWhileDictating = false
        // The cleanup model stays out of memory: doubtful words go by their chance, and pieces are made ready but not cleaned.
        model.settings.setOn(.nameQuestions, false)
        desk.models.polish = .ready
        _ = English.isEverydayWord("warm")
        DictationController.followEvery = 0.02
        var handed = 0
        desk.controller.onFinishedSentences = { id, text, context in
            handed += 1
            // The same work as in the app, up to the model, which is not loaded here.
            CleanupStep.workAhead(id, text, context, model.settings, desk.models, desk.store, model.cleaner)
        }
        // A thread of its own asks the main thread for a sign of life again and again.
        final class Waits: @unchecked Sendable { var all: [Double] = []; var isOn = true }
        let waits = Waits()
        await DictationTests.pause(1)
        desk.controller.start()
        Thread.detachNewThread {
            while waits.isOn {
                let asked = ContinuousClock.now
                DispatchQueue.main.sync {}
                waits.all.append((ContinuousClock.now - asked) / .milliseconds(1))
                usleep(500)
            }
        }
        await DictationTests.wait(240) { microphone.counts.seconds > EarlyHearing.longest + 1 }
        await DictationTests.pause(1)
        waits.isOn = false
        await DictationTests.pause(0.1)
        desk.controller.discard()
        func took(_ name: String, _ work: () -> Void) {
            let started = ContinuousClock.now
            work()
            say(String(format: "%@: %.1f ms", name, (ContinuousClock.now - started) / .milliseconds(1)))
        }
        took("words to listen for") { _ = Listening.heard(desk.store, model.settings) }
        took("spellings") { _ = desk.store.terms.filter(\.enabled) }
        took("a new word for the spell checker") { _ = English.isEverydayWord("qwertzuiopx") }
        let longest = waits.all.enumerated().sorted { $0.element > $1.element }.prefix(5)
        say("longest: " + longest.map { String(format: "%.1f ms (look %d)", $0.element, $0.offset) }.joined(separator: ", "))
        let sorted = waits.all.sorted()
        say("followed \(Int(microphone.counts.seconds)) s of a recording of 600 s, \(handed) times new sentences")
        say(String(format: "main thread busy: %.1f ms at most, %.1f ms 99.9 of 100, %.2f ms median, over %d looks",
            sorted.last ?? 0, sorted[sorted.count * 999 / 1_000], sorted[sorted.count / 2], sorted.count))
        return 0
    }

    // MARK: Run

    struct Answer: Codable {
        var lean: Double?
        var milliseconds: Double
    }

    /// `judge` answers a question with the cleanup model.
    static func run(judge: ((NameChooser.Spot, [String]) async -> Answer)? = nil) async -> Int32 {
        guard let manifest = manifest(), !manifest.clips.isEmpty else {
            say("No clips. Run scripts/dictation_eval_prepare.py first.")
            return 1
        }
        let words = manifest.directories.mapValues { list in
            // As the Directory saves a word: its capitals are restored unless it is everyday English.
            list.map { VocabularyTerm(text: $0.text, fixCase: !English.isEveryday($0.text), note: $0.note) }
        }
        var results: [(name: String, rows: [String: DictationScore])] = []
        for variant in (argument("--variants") ?? "v3+boost").split(separator: ",").map(String.init) {
            let parts = Set(variant.split(separator: "+").map(String.init))
            let listener = Listener(parts)
            var rows: [String: DictationScore] = [:]
            let helper = Transcriber()
            var asked = 0
            var askedMilliseconds: [Double] = []
            do {
                if parts.contains("boost") || parts.contains("evidence") { try await helper.prepareBoosting { _ in } }
                for (directory, terms) in words.sorted(by: { $0.key < $1.key }) {
                    let clips = manifest.clips.filter { $0.directory == directory }
                    guard !clips.isEmpty else { continue }
                    if parts.contains("boost") { try await helper.setVocabulary(terms) }
                    let finder = NameFinder(terms: terms)
                    for clip in clips {
                        let heard = try await listener.listen(clip)
                        var text = heard.text
                        var spent = heard.milliseconds
                        if parts.contains("boost") {
                            let boosted = try await cached("\(listener.name)+boost", clip.id) { () -> Listened in
                                let audio = try padded(clip, heard.lead)
                                let started = ContinuousClock.now
                                let swapped = await helper.boost(text: heard.text, tokens: heard.tokens, audio: audio)
                                return Listened(text: swapped.text, tokens: [], lead: 0, milliseconds: (ContinuousClock.now - started) / .milliseconds(1))
                            }
                            text = VocabularyText.apply(terms, to: boosted.text)
                            spent += boosted.milliseconds
                        }
                        if parts.contains("names") || parts.contains("judge") {
                            let started = ContinuousClock.now
                            let words = HeardWords(tokens: heard.tokens)
                            if words.texts != WordTime.split(heard.text) { say("\(clip.id): words and text differ") }
                            let spots = NameChooser.spots(in: words.texts, sure: words.sure, finder: finder)
                            var chosen: [NameChooser.Spot] = []
                            for spot in spots {
                                var isTerm = spot.chance >= NameChooser.clear || !parts.contains("judge") && !spot.isPlain && spot.chance >= 0.5
                                if !isTerm, parts.contains("judge"), let judge {
                                    let answer = try await cached("\(listener.name)+judge", "\(clip.id)-\(spot.words.lowerBound)-\(spot.term.key)") {
                                        await judge(spot, words.texts)
                                    }
                                    asked += 1
                                    askedMilliseconds.append(answer.milliseconds)
                                    isTerm = answer.lean.map { NameJudge.isTerm(spot, lean: $0) } ?? (!spot.isPlain && spot.chance >= 0.5)
                                    spent += answer.milliseconds
                                }
                                if isTerm { chosen.append(spot) }
                            }
                            text = chosen.isEmpty ? heard.text : NameChooser.apply(chosen, to: words.texts)
                            spent += (ContinuousClock.now - started) / .milliseconds(1)
                        }
                        if parts.contains("forms") {
                            text = SpokenForms.apply(text, place: clip.app == "code" || clip.set == "code" ? .code : .prose).text
                        }
                        // The Directory's spellings come after the spoken forms, as in the app.
                        if parts.contains("names") || parts.contains("judge") { text = VocabularyText.apply(terms, to: text) }
                        if parts.contains("evidence") { try await evidence(clip, heard, finder, helper, listener.name) }
                        rows[clip.id] = DictationScore(
                            clip: clip, heard: heard.text, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                            directory: terms.map(\.text), milliseconds: spent)
                    }
                }
            } catch {
                say("\(variant) stopped: \(error)")
                return 1
            }
            if asked > 0 {
                let times = askedMilliseconds.sorted()
                say("\(variant): asked \(asked) times in \(rows.count) clips, \(Int(times[times.count / 2])) ms median, \(Int(times[times.count * 9 / 10])) ms slowest tenth")
            }
            results.append((variant, rows))
            show(variant, rows, manifest.clips)
        }
        DictationScore.table(results, clips: manifest.clips)
        return 0
    }

    static func padded(_ clip: Clip, _ lead: Int) throws -> [Float] {
        let silence = [Float](repeating: 0, count: lead)
        return silence + (try audio(clip)) + silence
    }

    private static func show(_ variant: String, _ rows: [String: DictationScore], _ clips: [Clip]) {
        guard let most = argument("--show").flatMap(Int.init) else { return }
        for clip in clips.filter({ rows[$0.id]?.isWrong == true }).prefix(most) {
            say("\(variant) \(clip.id)\n   said  \(clip.text)\n   heard \(rows[clip.id]!.heard)\n   text  \(rows[clip.id]!.text)")
        }
    }

    // MARK: Evidence for choosing between what was heard and a Directory word

    struct Evidence: Codable {
        var words: [Int]
        var phrase: String
        var term: String
        var spelling: Double
        var sound: Double
        /// Log likelihood ratio of the sound: above 0 speaks for the term.
        var gain: Float
        var sure: Float
        var frames: Int
        /// Every word written there is ordinary English.
        var everyday: Bool
    }

    private static func evidence(
        _ clip: Clip, _ heard: Listened, _ finder: NameFinder, _ helper: Transcriber, _ name: String
    ) async throws {
        _ = try await cached("\(name)+evidence", clip.id) { () -> [Evidence] in
            guard !heard.tokens.isEmpty else { return [] }
            let reader = try await helper.soundReader()
            let words = HeardWords(tokens: heard.tokens)
            let places = finder.places(in: words.texts, floor: 0.55)
            guard !places.isEmpty, let scores = try await helper.soundScores(padded(clip, heard.lead)) else { return [] }
            return places.compactMap { place in
                guard let gain = reader.gain(of: finder.entries[place.entry], at: place.words, in: words, scores: scores) else { return nil }
                return Evidence(
                    words: [place.words.lowerBound, place.words.upperBound], phrase: words.texts[place.words].joined(separator: " "),
                    term: finder.entries[place.entry].term.text, spelling: place.spelling, sound: place.sound, gain: gain.gain,
                    sure: words.sure[place.words].min() ?? 0, frames: gain.frames,
                    everyday: words.texts[place.words].allSatisfy { English.isEveryday($0) })
            }
        }
    }
}
