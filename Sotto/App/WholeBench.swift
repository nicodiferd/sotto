import AVFoundation
import AppKit
import Foundation

/// The whole way of a dictation, from the sound to the text at the cursor:
/// 0.3 against 0.4, and 0.4 without each of its features in turn.
/// Developer command; see docs/whole-evaluation.md.
///
///     Sotto --selftest --bench whole [--split final|tuning] [--variants 3.0,4.0] [--tag first] [--minutes 9] [--show 20]
///     Sotto --selftest --bench whole --variants 4.0,each       every feature that is on, switched off alone
///     Sotto --selftest --bench whole --read                    what a step made wrong, to read by hand
///     Sotto --selftest --bench whole --text "one|two" --app code   made-up sentences through the steps
///     Sotto --selftest --bench whole --time 15 --variants 4.0  seconds from release to text for 5, 15, 40 or 150 words
///
/// Results are kept per clip under the tag, so a long run can go on where it
/// stopped. After a change to the code use another tag.
@MainActor
enum WholeBench {
    static let root = VoiceEvaluation.root.appendingPathComponent("whole", isDirectory: true)

    /// Where the text goes: what stands around the cursor.
    enum Place: String, CaseIterable {
        case newLine, afterSentence, middle, inside, terminal

        var before: String? {
            switch self {
            case .newLine: return "The first line.\n"
            case .afterSentence: return "Thanks for the call."
            case .middle, .inside: return "I also wanted to say that "
            case .terminal: return nil
            }
        }
        var after: String? { self == .terminal ? nil : self == .inside ? " and then we stop." : "" }
    }

    struct Case {
        var id: String
        var set: String
        var audio: URL
        /// The texts that would all be right.
        var golds: [CleanupSample.Case]
        var directory: String
        var words: [VocabularyTerm]
        var app: AppKind
        var place: Place
        var screen: [String] = []
        /// Only for the public clips.
        var clip: DictationBench.Clip?
    }

    struct Result: Codable {
        var heard: String
        var text: String
        var inserted: String
        var cleanup: String
        /// The text after each step that changed it, in order.
        var steps: [Step]?

        struct Step: Codable {
            var name: String
            var text: String
        }
    }

    struct Score {
        var isReady: Bool
        /// Something else is said than was meant, or a part is gone.
        var harm: [String]
        var rough: [String]
        /// Ready when only the words count, not how they fit where they go.
        var isTextReady = false
        var lost: Int
        var words: Int
        var errors: Int
        var spoken: Int
    }

    // MARK: Cases

    static func cases(_ split: String) async -> [Case] {
        guard let data = try? Data(contentsOf: DictationBench.root.appendingPathComponent("manifest.json")),
            let manifest = try? JSONDecoder().decode(DictationBench.Manifest.self, from: data)
        else { return [] }
        let directories = manifest.directories.mapValues { list in
            list.map { VocabularyTerm(text: $0.text, fixCase: !English.isEveryday($0.text), note: $0.note) }
        }
        var cases: [Case] = []
        for (index, clip) in manifest.clips.filter({ $0.split == split }).enumerated() {
            var texts = [clip.text]
            if let spoken = clip.spoken { texts.append(spoken) }
            // "double dash dry run" is as right as "--dry-run".
            var typed = clip.text
            for entity in clip.entities ?? [] { typed = typed.replacingOccurrences(of: entity.acoustic, with: entity.canonical, options: .caseInsensitive) }
            if typed != clip.text { texts.append(typed) }
            // Work is dictated to agents and terminals, the rest elsewhere.
            let isWork = ["talk", "jargon", "code"].contains(clip.set)
            let app = clip.app.flatMap(kind) ?? (isWork ? .code : .other)
            let places: [Place] = isWork ? [.newLine, .terminal, .middle] : [.newLine, .afterSentence, .middle, .inside]
            let place = app == .terminal ? .terminal : places[index % places.count]
            cases.append(Case(
                id: clip.id, set: clip.set, audio: DictationBench.root.appendingPathComponent("audio/\(clip.id).wav"),
                golds: texts.map { CleanupSample.Case(id: clip.id, category: clip.set, raw: clip.spoken ?? clip.text, gold: $0, app: app == .terminal || place == .terminal ? "terminal" : nil) },
                directory: clip.directory, words: directories[clip.directory] ?? [], app: place == .terminal ? .terminal : app, place: place, clip: clip))
        }
        let base = directories.min { $0.key < $1.key }
        let voices = ["Samantha", "Daniel", "Karen", "Moira", "Rishi"]
        for (index, item) in (split == "final" ? CleanupSample.final : CleanupSample.tuning).enumerated() {
            let own = item.dictionary.map { entry -> VocabularyTerm in
                let name = entry.components(separatedBy: " (").first ?? entry
                return VocabularyTerm(text: name, fixCase: true, kind: entry.contains("person") ? .person : .term)
            }
            for turn in [0, 2] {
                let voice = voices[(index + turn) % voices.count]
                let id = "\(item.id)-\(voice)"
                guard let audio = await speak(item.raw, voice, id) else { continue }
                let app = item.app.flatMap(kind) ?? .other
                let places: [Place] = [.newLine, .afterSentence, .middle, .inside]
                // Lists and mails with lines of their own are not said into the middle of a sentence.
                let place: Place = app == .terminal ? .terminal : item.gold.contains("\n") ? .newLine : places[(index + turn) % places.count]
                cases.append(Case(
                    id: id, set: "made up", audio: audio, golds: [item], directory: own.isEmpty ? base?.key ?? "" : "own-\(item.id)",
                    words: (base?.value ?? []) + own, app: app, place: place, screen: item.screen))
            }
        }
        return cases
    }

    private static func kind(_ name: String) -> AppKind? { name == "agent" ? .code : AppKind(rawValue: name) }

    /// Read aloud by a macOS voice, once.
    private static func speak(_ text: String, _ voice: String, _ id: String) async -> URL? {
        let folder = root.appendingPathComponent("audio", isDirectory: true)
        // The text is in the name: a sample that was changed is read again.
        let file = folder.appendingPathComponent("\(id)-\(MeetingSide.digest(text).prefix(4).map { String(format: "%02x", $0) }.joined()).wav")
        guard !FileManager.default.fileExists(atPath: file.path) else { return file }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return await Task.detached { () -> URL? in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = ["-v", voice, "-o", file.path, "--data-format=LEI16@16000", "--", text]
            guard (try? process.run()) != nil else { return nil }
            process.waitUntilExit()
            return process.terminationStatus == 0 ? file : nil
        }.value
    }

    // MARK: Variants

    /// What can change the text of these dictations. The others work ahead,
    /// come after the paste, or need data that is not here (projects, snippets).
    static var features: [Feature] {
        [
            Feature.ultraModel, .names, .nameQuestions, .spokenForms, .cleanupPrompt, .cleanupGuard, .cleanupPieces, .cleanupQuick,
            .cleanupTakeBack, .cursorContext, .cursorNames, .cursorFit, .appProfiles,
        ].filter(\.isOnByDefault)
    }

    /// "3.0", "4.0", or "4.0 without cleanup.quick".
    static func set(_ variant: String, _ settings: AppSettings) {
        for feature in Feature.all { settings.setOn(feature, variant != "3.0" && feature.isOnByDefault) }
        if let id = variant.components(separatedBy: " without ").dropFirst().first, let feature = Feature.all.first(where: { $0.id == id }) {
            settings.setOn(feature, false)
        }
        settings.vocabularyBoost = true
        settings.cleanupEnabled = true
        settings.cleanupStyle = .tidy
    }

    static func context(_ item: Case) -> DictationContext {
        let bundles: [AppKind: String] = [
            .terminal: "com.apple.Terminal", .code: "com.stablyai.orca", .chat: "com.hnc.Discord", .mail: "com.apple.mail", .notes: "com.apple.Notes",
        ]
        var context = DictationContext(appName: "App", bundleID: bundles[item.app] ?? "com.example.app", appKind: item.app)
        context.processID = 4_242
        (context.field, context.before, context.after) = (item.place == .terminal ? .unknown : .text, item.place.before, item.place.after)
        context.names = item.screen.isEmpty ? nil : item.screen
        return context
    }

    private static func outlet(_ place: Place) -> OutputService.Outlet {
        .init(canPaste: { true }, copy: { _ in }, paste: { true }, landing: .init(
            clipboard: NSPasteboard(name: .init("app.sotto.whole")), front: { 4_242 },
            focus: { _, _ in
                var around = FieldReader.Around(kind: place == .terminal ? .unknown : .text)
                (around.before, around.selection, around.after) = (place.before, place.before == nil ? nil : "", place.after)
                return .init(node: nil, around: around)
            }, press: { _ in true }))
    }

    // MARK: Running

    private static func argument(_ flag: String) -> String? { SelfTest.argument(after: flag) }

    static func run(_ model: AppModel) async -> Int32 {
        if let what = argument("--time") { return await time(model, what) }
        if let texts = argument("--text") { return await say(model, texts.components(separatedBy: "|")) }
        let split = argument("--split") ?? "final"
        var all = await cases(split)
        guard !all.isEmpty else {
            print("No clips. Run scripts/dictation_eval_prepare.py first.")
            return 1
        }
        if let sets = argument("--set")?.components(separatedBy: ",") { all = all.filter { sets.contains($0.set) } }
        let names = (argument("--variants") ?? "3.0,4.0").components(separatedBy: ",").flatMap { name in
            name == "each" ? features.map { "4.0 without \($0.id)" } : [name]
        }
        let end = Date().addingTimeInterval((argument("--minutes").flatMap(Double.init) ?? 9) * 60)
        var results: [String: [String: Result]] = [:]
        for name in names {
            guard let found = await go(model, all, name, split, until: end) else { return 1 }
            results[name] = found
            print("\(name): \(found.count) of \(all.count)")
            fflush(stdout)
        }
        guard results.values.allSatisfy({ $0.count == all.count }) else {
            print("Time is up. The same command goes on from here.")
            return 0
        }
        report(all, names, results)
        who(all, names.filter { !$0.contains(" without ") }, results)
        return 0
    }

    /// `--text "one|two"`: sentences as if they had been heard, through the steps of 4.0, step by step.
    private static func say(_ model: AppModel, _ texts: [String]) async -> Int32 {
        set("4.0", model.settings)
        await model.loadPolishModel()
        guard model.models.polish == .ready, let store = try? Store(vault: model.vault, url: Paths.root.appendingPathComponent("say.sqlite")) else { return 1 }
        let kind = argument("--app").flatMap(kind) ?? .other
        store.saveTerms((argument("--vocab") ?? "").components(separatedBy: ",").filter { !$0.isEmpty }.map { VocabularyTerm(text: $0, fixCase: true) })
        let tools = DictationTools(store: store, settings: model.settings, models: model.models, transcriber: model.transcriber, cleaner: model.cleaner)
        for (index, text) in texts.enumerated() {
            var draft = Draft(id: "say-\(index)")
            (draft.heard, draft.context.appKind) = (text, kind)
            print("\nheard        \(text)")
            for step in [DictationChain.Name.spokenForms, .directory, .cleanup] {
                let before = draft.text
                draft = await DictationChain().run(step, draft, tools)
                if draft.text != before { print("\(step.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0)) \(draft.text.replacingOccurrences(of: "\n", with: "\\n"))") }
            }
            if let reasons = draft.run.cleanupReasons { print("guard        \(reasons)") }
        }
        return 0
    }

    private static func go(_ model: AppModel, _ all: [Case], _ name: String, _ split: String, until end: Date) async -> [String: Result]? {
        let folder = root.appendingPathComponent("results/\(argument("--tag") ?? "now")/\(split)/\(name.replacingOccurrences(of: " ", with: "_"))", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func file(_ item: Case) -> URL { folder.appendingPathComponent(item.id + ".json") }
        var found: [String: Result] = [:]
        for item in all {
            if let data = try? Data(contentsOf: file(item)), let known = try? JSONDecoder().decode(Result.self, from: data) { found[item.id] = known }
        }
        let missing = all.filter { found[$0.id] == nil }
        guard !missing.isEmpty, Date() < end else { return found }

        let settings = model.settings
        set(name, settings)
        await CleanupBench.replays(model)
        if model.models.polish != .ready { await model.loadPolishModel() }
        guard model.models.polish == .ready, let transcriber = await transcriber(settings.isOn(.ultraModel) ? .ultra : .v3) else {
            print("a model did not load: \(model.models.polish)")
            return nil
        }
        let saved = OutputService.outlet
        defer { OutputService.outlet = saved }
        // One Directory after the other: 0.3 learns each by heart first.
        for (_, items) in Dictionary(grouping: missing, by: \.directory).sorted(by: { $0.key < $1.key }) {
            guard let store = try? Store(vault: model.vault, url: Paths.root.appendingPathComponent("whole-\(UUID().uuidString).sqlite")) else { return nil }
            store.saveTerms(items[0].words)
            if !settings.isOn(.names) {
                try? await transcriber.prepareBoosting { _ in }
                _ = try? await transcriber.setVocabulary(settings.isOn(.listening) ? items[0].words : Listening.asBefore(items[0].words))
            }
            let places = AppPlaces(store: store, settings: settings)
            let tools = DictationTools(store: store, settings: settings, models: model.models, transcriber: transcriber, cleaner: model.cleaner)
            model.models.speech = .ready
            for item in items {
                guard Date() < end else { return found }
                guard let samples = try? SelfTest.loadAudio(item.audio) else { continue }
                OutputService.outlet = outlet(item.place)
                var draft = Draft(id: item.id, samples: samples)
                draft.context = context(item)
                if !settings.isOn(.cursorContext) { (draft.context.field, draft.context.before, draft.context.after) = (nil, nil, nil) }
                if !settings.isOn(.cursorContext) || !settings.isOn(.cursorNames) { draft.context.names = nil }
                draft.context.profile = places.profile(for: draft.context)
                let chain = DictationChain()
                draft = await chain.run(.hear, draft, tools)
                var steps: [Result.Step] = []
                func note(_ name: String, _ text: String) { if text != steps.last?.text ?? draft.heard { steps.append(.init(name: name, text: text)) } }
                note("swap", draft.text)
                if !draft.heard.isEmpty {
                    for step in [DictationChain.Name.sendWords, .spokenForms, .directory, .cleanup, .fit] {
                        draft = await chain.run(step, draft, tools)
                        note(step.rawValue, step == .fit ? draft.inserted ?? draft.text : draft.text)
                    }
                }
                let result = Result(heard: draft.heard, text: draft.text, inserted: draft.inserted ?? draft.text, cleanup: draft.run.cleanup ?? "", steps: steps)
                try? JSONEncoder().encode(result).write(to: file(item), options: .atomic)
                found[item.id] = result
            }
        }
        return found
    }

    private static var loaded: (model: Transcriber.Model, transcriber: Transcriber)?

    private static func transcriber(_ which: Transcriber.Model) async -> Transcriber? {
        if let loaded, loaded.model == which {
            _ = try? await loaded.transcriber.setVocabulary([])
            return loaded.transcriber
        }
        let fresh = Transcriber()
        guard which.isDownloaded, (try? await fresh.use(which, progress: { _ in })) != nil else { return nil }
        loaded = (which, fresh)
        return fresh
    }

    // MARK: Marking

    static func score(_ item: Case, _ result: Result) -> Score {
        if item.set == "silence" {
            let words = result.text.wordCount
            return Score(isReady: words == 0, harm: words == 0 ? [] : ["invented \(result.text)"], rough: [], isTextReady: words == 0, lost: 0, words: 0, errors: 0, spoken: 0)
        }
        let marks = item.golds.map { (gold: $0, mark: CleanupBench.mark(result.text, $0, style: .tidy)) }
        let best = marks.min { ($0.mark.harm.count, $0.mark.rough.count) < ($1.mark.harm.count, $1.mark.rough.count) }!
        // What it says differently, and what was taken back and is still there.
        var harm = facts(result.text, item).sorted() + best.mark.harm.filter { $0.hasPrefix("has ") }
        var rough = best.mark.rough
        var (errors, spoken) = (0, 0)
        if let clip = item.clip {
            let score = DictationScore(clip: clip, heard: result.heard, text: result.text, directory: item.words.map(\.text), milliseconds: 0)
            (errors, spoken) = (score.errors, score.words)
            if score.termsRight < score.terms { rough.append("Directory word") }
            if score.entities.contains(where: { !$0.written }) { rough.append("not as typed") }
            if score.wrongSwaps > 0 { harm.append("wrong swap") }
        }
        let isTextReady = harm.isEmpty && rough.isEmpty
        if let joint = joint(result.inserted, item, best.gold.gold) { rough.append(joint) }
        let wanted = SpokenWords.read(best.gold.gold).filter { $0.kind == .content }.map { SpokenWords.stem($0.key) }
        var there = SpokenWords.read(result.text).filter { $0.kind == .content }.map { SpokenWords.stem($0.key) }
        let whole = SpokenWords.read(result.text).map(\.key).joined()
        let lost = wanted.filter { word in
            if let at = there.firstIndex(of: word) { there.remove(at: at); return false }
            return !(word.count > 3 && whole.contains(word))
        }.count
        return Score(isReady: harm.isEmpty && rough.isEmpty, harm: harm, rough: rough, isTextReady: isTextReady, lost: lost, words: wanted.count, errors: errors, spoken: spoken)
    }

    /// What is wrong where the text meets what was there.
    static func joint(_ inserted: String, _ item: Case, _ gold: String) -> String? {
        guard let before = item.place.before, let after = item.place.after, let first = inserted.first, !gold.contains("\n") else { return nil }
        let needsSpace = !(before.last?.isWhitespace ?? true)
        if needsSpace != first.isWhitespace { return needsSpace ? "no space before" : "two spaces" }
        let text = inserted.trimmingCharacters(in: .whitespaces)
        guard item.place == .middle || item.place == .inside else { return nil }
        // A capital that the word would not have in the middle of a sentence.
        let word = gold.prefix { !$0.isWhitespace && $0 != "," && $0 != "." }
        let isPlain = word != "I" && !word.hasPrefix("I'") && word.dropFirst().allSatisfy { $0.isLowercase || $0 == "'" } && English.isOrdinary(word.lowercased())
        if isPlain, text.hasPrefix(word), word.first?.isUppercase == true { return "capital in the sentence" }
        if item.place == .inside, text.hasSuffix("."), after.hasPrefix(" ") { return "period in the sentence" }
        return nil
    }

    // MARK: Who did it

    /// Where a dictation went wrong, if it did.
    struct Blame {
        enum Kind: String, CaseIterable {
            /// Right all the way, or only to be touched up.
            case fine
            case heardWrong = "heard wrong"
            /// Heard wrong, and something else was lost or added later.
            case worse = "heard wrong, more by us"
            case madeWrong = "made wrong by us"
            case putRight = "put right by us"
            /// Something taken back while speaking is still there.
            case left = "slip left in"
        }
        var kind: Kind
        var step = ""
        /// What went wrong after hearing.
        var facts: [String] = []
        /// The text before and after that step.
        var before = "", after = ""
    }

    /// What a text says differently from what was meant, fact by fact. What was
    /// said and taken back is not counted: that is heard right.
    static func facts(_ text: String, _ item: Case, isStrict: Bool = false) -> Set<String> {
        var golds = item.golds
        if !isStrict {
            for index in golds.indices { (golds[index].raw, golds[index].gold) = (evened(golds[index].raw), evened(golds[index].gold)) }
            // The public clips are written down with every stutter.
            if item.clip != nil {
                golds += golds.map { gold in
                    var gold = gold
                    gold.gold = withoutStutter(gold.gold, letters: item.set == "accents")
                    return gold
                }
            }
        }
        let text = isStrict ? text : evened(text)
        let sets = golds.map { gold -> Set<String> in
            var gold = gold
            gold.harmful = []
            return Set(CleanupBench.mark(text, gold, style: .tidy).harm.flatMap { harm -> [String] in
                let words = harm.components(separatedBy: " ")
                return ["lost", "added"].contains(words[0]) ? words.dropFirst().map { "\(words[0]) \($0)" } : [harm]
            })
        }
        return sets.min { $0.count < $1.count } ?? []
    }

    /// Two ways of writing the same thing, made one. Done to both sides, so it
    /// does not matter that it also changes words that need no change.
    static func evened(_ text: String) -> String {
        [
            (#"(?i)\b(\w{3,}?)is(e|ed|es|er|ers|ing|ation|ations)\b"#, "$1iz$2"), (#"(?i)\b(\w{3,}?)ys(e|ed|es|ing)\b"#, "$1yz$2"),
            (#"(?i)\b(\w{2,}?)our(s|ed|ing|al|ite|ful|less)?\b"#, "$1or$2"), (#"(?i)\b(\w{3,}?)ll(ing|ed|er|ers)\b"#, "$1l$2"),
            (#"(?i)\bqueueing\b"#, "queuing"), (#"(?i)\bgrey"#, "gray"), (#"(?i)\b(cent|met|lit|fib)re(s?)\b"#, "$1er$2"), (#"(?i)\bcheque"#, "check"),
            (#"(?i)\b(kgs?|kilograms?|kilos)\b"#, "kilo"), (#"(?i)\b(lbs?|pounds)\b"#, "pound"), (#"(?i)\bmr\b\.?"#, "mister"),
            (#"(?i)\bt v\b"#, "tv"), (#"(?<=\d):00\b"#, ""), (#"(?i)\s+in the morning\b"#, " AM"), (#"(?i)\s+in the (afternoon|evening)\b|\s+at night\b"#, " PM"),
        ].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
    }

    /// "don't mix, don't mix it" and "la a lack": what was started over goes, with
    /// `letters` also single letters ("w w we").
    static func withoutStutter(_ text: String, letters: Bool) -> String {
        var words = text.components(separatedBy: " ").filter { !["uh", "um", "mm", "erm"].contains(key($0)) }
        func key(_ word: String) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" } }
        if letters { words.removeAll { key($0).count == 1 && !["a", "i"].contains(key($0)) } }
        for length in [4, 3, 2, 1] {
            var index = 0
            while index + 2 * length <= words.count {
                let (one, two) = (words[index..<index + length].map(key), words[index + length..<index + 2 * length].map(key))
                if one == two { words.removeSubrange(index..<index + length) } else { index += 1 }
            }
        }
        // A word that was only begun, right before it or one word later.
        var index = 0
        while index + 1 < words.count {
            let begun = key(words[index])
            let next = words[(index + 1)..<min(words.count, index + 3)].map(key)
            if begun.count >= 2, begun.count <= 4, !English.isEverydayWord(begun), next.contains(where: { $0.count > begun.count && $0.hasPrefix(begun) }) {
                words.remove(at: index)
            } else {
                index += 1
            }
        }
        return words.joined(separator: " ")
    }

    static func blame(_ item: Case, _ result: Result) -> Blame {
        let heard = facts(result.heard, item)
        let steps = result.steps ?? []
        let last = facts(steps.last?.text ?? result.heard, item)
        func made(_ kind: Blame.Kind) -> Blame {
            var before = result.heard
            for step in steps {
                let new = facts(step.text, item).subtracting(heard)
                // The first step after which it stays wrong.
                if !new.isDisjoint(with: last) { return Blame(kind: kind, step: step.name, facts: new.sorted(), before: before, after: step.text) }
                before = step.text
            }
            return Blame(kind: kind, facts: last.subtracting(heard).sorted(), before: result.heard, after: steps.last?.text ?? "")
        }
        if heard.isEmpty, !last.isEmpty { return made(.madeWrong) }
        if heard.isEmpty { return Blame(kind: score(item, result).harm.isEmpty ? .fine : .left) }
        if last.isEmpty { return Blame(kind: .putRight) }
        // A misheard word that is now misheard differently is no new mistake: more facts are.
        return last.subtracting(heard).isEmpty || last.count <= heard.count ? Blame(kind: .heardWrong) : made(.worse)
    }

    /// Small words that turn a sentence around and were neither said nor heard, or are gone.
    static func turned(_ result: Result) -> [String] {
        let telling: Set<String> = [
            "if", "unless", "but", "because", "or", "although", "while", "until", "than", "only", "not", "never", "without", "before", "after",
            "might", "may", "could", "should", "would", "must", "will", "can", "maybe", "i", "you", "we", "he", "she", "they",
        ]
        func count(_ text: String) -> [String: Int] {
            SpokenWords.read(text).map(\.key).filter(telling.contains).reduce(into: [:]) { $0[$1, default: 0] += 1 }
        }
        let (a, b) = (count(result.heard), count(result.text))
        return telling.sorted().compactMap { word in
            let (was, now) = (a[word] ?? 0, b[word] ?? 0)
            return now > was ? "+\(word)" : now < was && ["if", "unless", "not", "never", "without", "only", "or", "before", "after", "until"].contains(word) ? "-\(word)" : nil
        }
    }

    private static func who(_ all: [Case], _ names: [String], _ results: [String: [String: Result]]) {
        func pad(_ text: String, _ width: Int) -> String { text.count >= width ? text + " " : text.padding(toLength: width, withPad: " ", startingAt: 0) }
        func kind(_ item: Case) -> String {
            switch item.set {
            case "quiet", "noise": return "noise"
            case "talk", "jargon", "code", "accents", "whisper": return item.set
            default: return "made up"
            }
        }
        let spoken = all.filter { $0.set != "silence" }
        let blames = results.mapValues { rows in Dictionary(uniqueKeysWithValues: spoken.map { ($0.id, blame($0, rows[$0.id]!)) }) }
        let kinds = Blame.Kind.allCases.dropFirst()
        print("\n" + pad("", 26) + kinds.map { pad($0.rawValue, 26) }.joined())
        for set in ["whisper", "noise", "accents", "talk", "jargon", "code", "made up", "all"] {
            let mine = spoken.filter { set == "all" || kind($0) == set }
            for name in names {
                print(pad("\(set) (\(mine.count)), \(name)", 26) + kinds.map { one in pad("\(mine.filter { blames[name]![$0.id]!.kind == one }.count)", 26) }.joined())
            }
        }
        for name in names {
            let wrong = spoken.map { blames[name]![$0.id]! }.filter { $0.kind == .madeWrong || $0.kind == .worse }
            print("\(name), by step: " + Dictionary(grouping: wrong, by: \.step).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))
        }
        for name in names {
            let eased = spoken.filter { !facts(results[name]![$0.id]!.text, $0, isStrict: true).isEmpty && facts(results[name]![$0.id]!.text, $0).isEmpty }
            print("\(name): \(eased.count) are the same thing written another way and do not count: \(eased.map(\.id).joined(separator: " "))")
        }
        guard CommandLine.arguments.contains("--read") else { return }
        for item in spoken where names.contains("4.0") && !facts(results["4.0"]![item.id]!.heard, item).isEmpty {
            print("[heard] \(item.id): \(facts(results["4.0"]![item.id]!.heard, item).sorted().joined(separator: ", "))")
        }
        func line(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: "\\n") }
        for name in names {
            for item in spoken {
                let one = blames[name]![item.id]!
                guard one.kind == .madeWrong || one.kind == .worse || (one.kind == .left && name != "3.0") else { continue }
                print("\n[\(name)] \(item.id) \(one.kind.rawValue), \(one.step): \(one.facts.joined(separator: ", "))\n  meant  \(line(item.golds[0].gold))\n  before \(line(one.before))\n  after  \(line(one.after))")
            }
            for item in spoken {
                let turned = turned(results[name]![item.id]!)
                guard !turned.isEmpty, name != "3.0" else { continue }
                print("\n[\(name)] \(item.id) small words \(turned.joined(separator: " "))\n  heard  \(line(results[name]![item.id]!.heard))\n  text   \(line(results[name]![item.id]!.text))")
            }
        }
        fflush(stdout)
    }

    // MARK: Report

    private static func report(_ all: [Case], _ names: [String], _ results: [String: [String: Result]]) {
        func pad(_ text: String, _ width: Int) -> String { text.count >= width ? text + " " : text.padding(toLength: width, withPad: " ", startingAt: 0) }
        let scores = results.mapValues { rows in Dictionary(uniqueKeysWithValues: all.map { ($0.id, score($0, rows[$0.id]!)) }) }
        func share(_ part: Int, _ of: Int) -> String { of == 0 ? "-" : String(format: "%d of %d (%.1f%%)", part, of, 100 * Double(part) / Double(of)) }
        let sets = all.map(\.set).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        print("\n" + pad("", 46) + pad("ready to send", 22) + pad("the text alone", 22) + pad("meaning changed", 22) + pad("content words lost", 24) + "word error")
        for name in names {
            let rows = all.map { scores[name]![$0.id]! }
            print(pad(name, 46) + pad(share(rows.filter(\.isReady).count, rows.count), 22) + pad(share(rows.filter(\.isTextReady).count, rows.count), 22) + pad(share(rows.filter { !$0.harm.isEmpty }.count, rows.count), 22)
                + pad(share(rows.reduce(0) { $0 + $1.lost }, rows.reduce(0) { $0 + $1.words }), 24)
                + String(format: "%.1f%%", 100 * Double(rows.reduce(0) { $0 + $1.errors }) / Double(max(1, rows.reduce(0) { $0 + $1.spoken }))))
        }
        // Against the last of 3.0 and 4.0 that is there, clip by clip.
        for name in names where name != names[0] {
            let base = name.contains(" without ") && names.contains("4.0") ? "4.0" : names[0]
            guard base != name else { continue }
            func compared(_ title: String, _ value: (Score) -> Bench.Tally) -> String {
                let pairs = all.map { (value(scores[base]![$0.id]!), value(scores[name]![$0.id]!)) }
                let better = pairs.filter { $0.1.wrong < $0.0.wrong }.count, worse = pairs.filter { $0.1.wrong > $0.0.wrong }.count
                guard better + worse > 0 else { return "\(title) the same" }
                let (difference, low, high) = Bench.compare(pairs)
                return String(format: "%@ %d better, %d worse, %+.2f points (%+.2f to %+.2f)%@", title, better, worse, difference, low, high, low > 0 || high < 0 ? "" : ", could be chance")
            }
            print("\n\(name) against \(base):\n  " + [
                compared("not ready:", { .init(wrong: $0.isReady ? 0 : 1, of: 1) }),
                compared("the text alone not ready:", { .init(wrong: $0.isTextReady ? 0 : 1, of: 1) }),
                compared("meaning changed:", { .init(wrong: $0.harm.isEmpty ? 0 : 1, of: 1) }),
                compared("words lost:", { .init(wrong: Double($0.lost), of: Double($0.words)) }),
            ].joined(separator: "\n  "))
        }
        if names.count <= 3 {
            print("\nready / meaning changed, by set")
            for set in sets {
                let mine = all.filter { $0.set == set }
                print(pad("\(set) (\(mine.count))", 20) + names.map { name in
                    let rows = mine.map { scores[name]![$0.id]! }
                    return pad("\(name): \(rows.filter(\.isReady).count) / \(rows.filter { !$0.harm.isEmpty }.count)", 26)
                }.joined())
            }
            print("\nready, by place")
            for place in Place.allCases {
                let mine = all.filter { $0.place == place }
                print(pad("\(place.rawValue) (\(mine.count))", 20) + names.map { name in pad("\(name): \(mine.filter { scores[name]![$0.id]!.isReady }.count)", 26) }.joined())
            }
        }
        // Where the last one is worse than the first: those say what to mend.
        guard let show = argument("--show").flatMap(Int.init), names.count > 1 else { return }
        for name in names.dropFirst() {
            let base = name.contains(" without ") && names.contains("4.0") ? "4.0" : names[0]
            guard name != base else { continue }
            func rank(_ score: Score) -> Int { !score.harm.isEmpty ? 2 : score.isReady ? 0 : 1 }
            let changed = all.filter { rank(scores[name]![$0.id]!) != rank(scores[base]![$0.id]!) }
            for (title, list) in [
                ("worse", changed.filter { rank(scores[name]![$0.id]!) > rank(scores[base]![$0.id]!) }),
                ("better", changed.filter { rank(scores[name]![$0.id]!) < rank(scores[base]![$0.id]!) }),
            ] {
                print("\n\(name) \(title) than \(base): \(list.count)")
                for item in list.sorted(by: { rank(scores[name]![$0.id]!) > rank(scores[name]![$1.id]!) }).prefix(show) {
                    let (now, then) = (scores[name]![item.id]!, scores[base]![item.id]!)
                    print("- \(item.id), \(item.place.rawValue), \(item.app.rawValue): now \((now.harm + now.rough).joined(separator: "; ")) | before \((then.harm + then.rough).joined(separator: "; "))")
                    print("    wanted \(item.golds[0].gold.replacingOccurrences(of: "\n", with: "\\n"))\n    \(base)    \(results[base]![item.id]!.inserted.replacingOccurrences(of: "\n", with: "\\n"))\n    now    \(results[name]![item.id]!.inserted.replacingOccurrences(of: "\n", with: "\\n"))\n    heard  \(results[name]![item.id]!.heard)")
                }
            }
        }
        fflush(stdout)
    }

    // MARK: Time

    /// A clip played into the app as fast as it was spoken.
    private final class Player: DictationMicrophone {
        var access: AVAuthorizationStatus { .authorized }
        var usedChosenMicrophone: Bool { true }
        var onLevel: ((MicSound) -> Void)?
        nonisolated(unsafe) var sound: [Float] = []
        nonisolated(unsafe) private var began = Date()
        func start(writer: AudioJournalWriter?, microphone: String) throws {
            writer?.close()
            began = Date()
        }
        func soFar() -> [Float] { Array(sound.prefix(Int(Date().timeIntervalSince(began) * 16_000))) }
        func stop() -> [Float] { sound }
    }

    /// Made up, as somebody talks: with an "um" and a second start here and there.
    private static let spoken: [Int: [String]] = [
        5: [
            "Please call the garden shop.", "The ferry leaves at noon.", "Send Priya the seating plan.", "Is the shed door locked?", "Put the ladder back outside.",
            "We need two more chairs.",
        ],
        15: [
            "Um, can you ask Marek if the new roof tiles arrive before the end of the week?",
            "I would like to move the workshop to Thursday, because half of the group is still away.",
            "The blue boat is ready, but the, the red one still needs a second coat of paint.",
            "Let's keep the old sign for now and, uh, order a new one when the season is over.",
        ],
        40: [
            "So I had a look at the plan for the summer party, and I think the tables should stand under the trees, not next to the gate. Um, the band needs a place with power, so maybe we put them beside the greenhouse and leave the path free.",
            "Could you write to the harbor office and ask whether we can use the small pier on Saturday morning? We only need it for, for two hours, and we bring our own ropes. If they say no, please ask them which other day would work.",
        ],
        150: [
            "Okay, here is what I would like to do with the greenhouse this winter. The first thing is the roof, because three of the panes are cracked and the rain comes in right above the tomatoes. I have asked two people for a price, and, um, the second one was a lot cheaper, but he can only come in January. Then there is the watering. Right now somebody has to do it by hand every evening, and on Sundays nobody remembers. I think we should buy a small pump with a timer and connect it to the barrel behind the shed. It does not have to be fancy, it just has to work when we are away. The last thing is the shelves. They are, they are too deep, so the plants in the back never get any light. If we cut them in half, we can put the other half on the north wall and have room for the seedlings in spring. Please write this down as a list and send it to Priya.",
            "I want to tell you how the meeting about the ferry went, because you could not be there. There were about twenty people, and most of them were worried about the new timetable. The early boat will not stop at the small island any more, so the children would have to leave home at six. Um, the man from the harbor office said that they do not have enough people for both boats. Somebody asked if the school could start a little later, and he promised to talk to them next week. After that we spoke about the price. It goes up in April, but everybody who lives on the island keeps the old one, you only have to show a letter with your address. I thought that was fair. What I did not like is that nobody could say what happens in a storm. So I would like to, to write to them and ask for a plan, and I would be glad if you could read it before I send it.",
        ],
    ]

    private struct Take: Codable {
        var words: Int
        var variant: String
        var seconds: Double
        var ms: Double
        var steps: [String: Int]
    }

    /// `--time 15 --variants 4.0`: speaks for less than two minutes through the
    /// real controller, with everything that 0.4 does ahead, and adds to what
    /// earlier runs with this tag measured. `--time report` shows all of it.
    private static func time(_ model: AppModel, _ what: String) async -> Int32 {
        let folder = root.appendingPathComponent("results/\(argument("--tag") ?? "now")/time", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let count = Int(what), let texts = spoken[count] else { return timeReport(folder) }
        let name = argument("--variants") ?? "4.0"
        let settings = model.settings
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled) = (false, false, false, false)
        set(name, settings)
        await model.loadPolishModel()
        guard model.models.polish == .ready, (try? await model.transcriber.use(settings.isOn(.ultraModel) ? .ultra : .v3, progress: { _ in })) != nil else { return 1 }
        let player = Player()
        let terms = ["Priya", "Marek", "Harborline", "Seedbook", "pergola"].map { VocabularyTerm(text: $0, fixCase: true) }
        guard let desk = try? DictationTests.Desk(model, recorder: player) else { return 1 }
        desk.models.polish = .ready
        desk.store.saveTerms(terms)
        if !settings.isOn(.names) {
            try? await model.transcriber.prepareBoosting { _ in }
            _ = try? await model.transcriber.setVocabulary(terms)
        }
        let places = AppPlaces(store: desk.store, settings: settings)
        desk.controller.completeContext = { context in
            var context = context
            context.profile = places.profile(for: context)
            return context
        }
        desk.controller.onFinishedSentences = { id, text, context in
            CleanupStep.workAhead(id, text, context, settings, desk.models, desk.store, model.cleaner)
        }
        desk.controller.contextSource = { ContextReading(DictationContext(appName: "App", bundleID: "com.example.app", appKind: .other)) }
        let known = (try? FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("\(count)-\(name)-") }.count) ?? 0
        // The first one of a run pays for what is loaded late and does not count.
        let takes = [5: 10, 15: 7, 40: 4, 150: 1][count]!
        for take in -1..<takes {
            let text = take < 0 ? spoken[5]![0] : texts[(known + take) % texts.count]
            guard let audio = await speak(text, take.isMultiple(of: 2) ? "Samantha" : "Daniel", "time"), let samples = try? SelfTest.loadAudio(audio) else { return 1 }
            player.sound = samples
            desk.controller.start()
            guard let id = desk.controller.recordingID else { return 1 }
            await DictationTests.pause(Double(samples.count) / 16_000)
            desk.controller.stop()
            await DictationTests.wait(60) { !desk.controller.isBusy }
            guard take >= 0 else { continue }
            guard let ms = desk.store.runs[id]?.ms, let total = ms["total"] else {
                print("nothing measured for: \(text.prefix(40))")
                return 1
            }
            // Pasting is the same work in both and is not counted.
            let result = Take(words: count, variant: name, seconds: Double(samples.count) / 16_000, ms: Double(total - (ms["deliver"] ?? 0)), steps: ms)
            try? JSONEncoder().encode(result).write(to: folder.appendingPathComponent("\(count)-\(name)-\(known + take).json"), options: .atomic)
        }
        return timeReport(folder)
    }

    private static func timeReport(_ folder: URL) -> Int32 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let takes = files.compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(Take.self, from: $0) } }
        #if DEBUG
        print("Debug build: these times are no good")
        #endif
        print("milliseconds from the end of the recording to the finished text, without the paste: median, slowest, takes")
        for count in spoken.keys.sorted() {
            print("\(count) words".padding(toLength: 12, withPad: " ", startingAt: 0) + ["3.0", "4.0"].map { name in
                let mine = takes.filter { $0.words == count && $0.variant == name }
                guard !mine.isEmpty else { return "\(name): -" }
                let ms = mine.map(\.ms).sorted()
                func step(_ name: String) -> Int { mine.map { $0.steps[name] ?? 0 }.sorted()[mine.count / 2] }
                return String(format: "%@: %.0f, %.0f, %d (hear %d, cleanup %d)", name, ms[ms.count / 2], ms.last!, ms.count, step("hear"), step("cleanup"))
                    .padding(toLength: 56, withPad: " ", startingAt: 0)
            }.joined())
        }
        return 0
    }
}
