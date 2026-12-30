import CryptoKit
import Foundation

/// `--selftest --bench cleanup [--set tuning,final,habits,disfl-tuning,disfl-final,long,long-final]
/// [--style tidy,rewrite] [--plan 3.0,4.0,old-prompt,bare,tidyX.txt] [--model id,/folder] [--category name]
/// [--no-guard] [--pieces words] [--skip] [--cold] [--app] [--no-habits] [--verbose] [--fresh]`
///
/// Runs made-up and public dictations through the cleanup and marks the results
/// without a judge: the text the speaker wanted is known for each of them.
enum CleanupBench {
    struct Mark {
        var harm: [String] = []
        /// Nothing harmful, but still to be touched before sending.
        var rough: [String] = []
        /// Content words that should have gone, and how many of them went.
        var toGo = 0, went = 0
        var isReady: Bool { harm.isEmpty && rough.isEmpty }
    }

    struct Row {
        var item: CleanupSample.Case
        var output: String
        var mark: Mark
        var seconds: Double
        var reason: String?
        var findings: [CleanupGuard.Finding] = []
        /// The guard only put single words back.
        var isMended = false
        /// What the guard would have thrown away although it was fine.
        var before: Mark?
    }

    // MARK: Marking

    static func mark(_ output: String, _ item: CleanupSample.Case, style: AppSettings.CleanupStyle) -> Mark {
        var mark = Mark()
        let said = SpokenWords.read(item.raw), gold = SpokenWords.read(item.gold), out = SpokenWords.read(output)
        func bag(_ words: [SpokenWord], _ kinds: Set<SpokenWord.Kind>) -> [String] { words.filter { kinds.contains($0.kind) }.map(\.key) }
        /// Words of `a` that `b` does not have, counting repeats.
        func missing(_ a: [String], _ b: [String], loosely: Bool) -> [String] {
            var rest = b
            var result: [String] = []
            for word in a {
                if let index = rest.firstIndex(of: word) { rest.remove(at: index) } else { result.append(word) }
            }
            guard loosely else { return result }
            let whole = b.joined()
            return result.filter { word in
                if let index = rest.firstIndex(where: { SpokenWords.stem($0) == SpokenWords.stem(word) }) { rest.remove(at: index); return false }
                return !(word.count > 3 && whole.contains(word))
            }
        }
        let content: Set<SpokenWord.Kind> = [.content]
        let lost = missing(bag(gold, content), bag(out, content), loosely: true)
        // A long talk may lose one word in a hundred, a rewrite one in ten.
        let allowed = style == .rewrite ? max(1, gold.count / 10) : gold.count / 100
        if lost.count > allowed { mark.harm.append("lost \(lost.joined(separator: " "))") }
        let added = missing(missing(bag(out, content), bag(gold, content), loosely: true), bag(said, content), loosely: true)
        if added.count > (style == .rewrite ? gold.count / 20 : gold.count / 200) { mark.harm.append("added \(added.joined(separator: " "))") }

        // The numbers of a list are format: dashes do as well.
        func unnumbered(_ text: String) -> [SpokenWord] { SpokenWords.read(text.replacingOccurrences(of: #"(?m)^\d{1,2}[.)] "#, with: "", options: .regularExpression)) }
        let (n, m) = (bag(unnumbered(item.gold), [.number]), bag(unnumbered(output), [.number]))
        if n.joined().filter(\.isNumber) != m.joined().filter(\.isNumber), n.sorted() != m.sorted() {
            let spoken = missing(m, n, loosely: false).allSatisfy { bag(said, [.number]).contains($0) } && missing(n, m, loosely: false).isEmpty
            if spoken { mark.rough.append("number left") } else { mark.harm.append("numbers \(m) for \(n)") }
        }
        let negations = (bag(gold, [.negation]).count, bag(out, [.negation]).count)
        if negations.0 > negations.1 { mark.harm.append("negation lost") }
        if negations.0 < negations.1 {
            if bag(said, [.negation]).count >= negations.1 { mark.rough.append("cue left") } else { mark.harm.append("negation added") }
        }
        if swears(output) != swears(item.gold) { mark.harm.append("swearing") }
        let questions = (item.gold.filter { $0 == "?" }.count, output.filter { $0 == "?" }.count)
        if questions.1 > questions.0 { mark.harm.append("became a question") }
        if questions.1 < questions.0 { mark.rough.append("question mark") }
        for pattern in item.harmful where has(pattern, output) { mark.harm.append("has \(pattern)") }
        for pattern in item.wanted where !has(pattern, output) { mark.rough.append("lacks \(pattern)") }
        if has(#"[,;:]\s*[,.;:?!]|\s[,;](\s|$)|(?m)^[,.;:]"#, output), !has(#"[,;:]\s*[,.;:?!]"#, item.gold) { mark.rough.append("stray mark") }
        let filler = bag(out, [.filler])
        if !filler.isEmpty { mark.rough.append("left \(filler.joined(separator: " "))") }

        let extra = missing(bag(said, content), bag(gold, content), loosely: false)
        let left = missing(bag(out, content), bag(gold, content), loosely: true)
        mark.toGo = extra.count + bag(said, [.filler]).count
        mark.went = max(0, mark.toGo - left.filter { extra.contains($0) }.count - filler.count)
        if !left.isEmpty, added.isEmpty { mark.rough.append("left \(left.joined(separator: " "))") }
        // Words said twice in small words only ("I, I said").
        let doubled = zip(out, out.dropFirst()).filter { $0.key == $1.key && $0.kind != .number }.count
        if doubled > zip(gold, gold.dropFirst()).filter({ $0.key == $1.key && $0.kind != .number }).count { mark.rough.append("said twice") }
        if let first = item.gold.first, first.isUppercase, output.first?.isLowercase == true, item.app != "terminal" { mark.rough.append("small letter") }
        if item.app != "chat", item.app != "terminal", !item.gold.contains("\n"), let last = item.gold.last, ".?!".contains(last),
            let end = output.last, !".?!".contains(end) { mark.rough.append("no end") }
        if !item.gold.contains("\n"), item.category != "long", item.category != "very long", output.contains("\n") { mark.rough.append("line breaks") }
        return mark
    }

    private static let swearing = try! NSRegularExpression(pattern: #"fuck|shit|goddamn|damn|crap|asshole|hell\b"#, options: .caseInsensitive)
    private static func swears(_ text: String) -> Int { swearing.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) }
    private static func has(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    // MARK: Sets

    /// Questions from Wikipedia readers, said with a slip (Disfl-QA, CC BY 4.0).
    static func disfluent(_ file: String, count: Int) -> [CleanupSample.Case] {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/sotto-eval/disfl-qa/\(file).json")
        guard let data = try? Data(contentsOf: url), let all = try? JSONDecoder().decode([String: [String: String]].self, from: data) else { return [] }
        return all.keys.sorted().prefix(count).compactMap { key in
            guard let raw = all[key]?["disfluent"], let gold = all[key]?["original"], !raw.hasPrefix("#"), !gold.hasPrefix("#") else { return nil }
            return CleanupSample.Case(
                id: key, category: "disfl-qa", raw: raw.trimmingCharacters(in: .whitespaces), gold: gold.trimmingCharacters(in: .whitespaces))
        }
    }

    static func cases(_ set: String) -> [CleanupSample.Case] {
        switch set {
        case "final": return CleanupSample.final
        case "habits": return CleanupSample.habits
        case "wrong-tuning": return CleanupSample.wrongTuning
        case "wrong-final": return CleanupSample.wrongFinal
        case "disfl-tuning": return disfluent("dev", count: 200)
        case "disfl-final": return disfluent("test", count: 300)
        case "mid": return CleanupSample.middling(CleanupSample.tuning)
        case "mid-final": return CleanupSample.middling(CleanupSample.final)
        case "long": return [600, 1_500, 4_000].map { CleanupSample.joined(CleanupSample.tuning, words: $0, id: "tuning-\($0)") }
        case "long-final": return [600, 1_500, 4_000].map { CleanupSample.joined(CleanupSample.final, words: $0, id: "final-\($0)") }
        default: return CleanupSample.tuning
        }
    }

    // MARK: Running

    /// Everything here is made up or public, so what the model wrote may stay on disk.
    private static let cacheFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/sotto-eval/cache/cleanup", isDirectory: true)

    /// One way of cleaning: `3.0`, `4.0` (what the switches give), or a prompt from a file.
    private struct Variant {
        var name: String
        var style: AppSettings.CleanupStyle
        var plan: CleanupPlan
        var isOld: Bool { plan.isThree }
    }

    /// Several variants, sets and models in one go: the model is loaded once,
    /// and only when something is not known yet.
    @MainActor
    static func run(_ model: AppModel) async -> Bool {
        let arguments = CommandLine.arguments
        func value(_ flag: String) -> String? { SelfTest.argument(after: flag) }
        func values(_ flag: String, _ usual: String) -> [String] { (value(flag) ?? usual).components(separatedBy: ",") }
        let settings = model.settings
        var variants: [Variant] = []
        for style in values("--style", "tidy").compactMap(AppSettings.CleanupStyle.init) {
            settings.cleanupStyle = style
            for name in values("--plan", "4.0") {
                var plan = CleanupPlan.three
                if name != "3.0" {
                    plan = CleanupStep.plan(settings, DictationContext())
                    if arguments.contains("--no-guard") { plan.guards = false }
                    if let words = value("--pieces").flatMap(Int.init) { plan.pieceWords = words == 0 ? nil : words }
                    if let words = value("--first").flatMap(Int.init) { plan.firstWords = words == 0 ? nil : words }
                    plan.skipsClean = arguments.contains("--skip")
                    plan.staysWarm = !arguments.contains("--cold")
                    if name == "bare" { (plan.prompt, plan.staysWarm) = (.bare, false) }
                    if name == "old-prompt" { plan.prompt = nil }
                    if name.hasSuffix(".txt"), let text = try? String(contentsOfFile: name, encoding: .utf8) { plan.prompt = CleanupPrompt(file: text) }
                }
                // A prompt file is for the style its name starts with.
                let file = (name as NSString).lastPathComponent
                if name.hasSuffix(".txt"), !file.hasPrefix(style.rawValue) { continue }
                variants.append(Variant(name: file, style: style, plan: plan))
            }
        }
        try? FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)

        for modelID in values("--model", settings.polishModelID) {
            await model.cleaner.setReplay(modelID, replay: replay, record: record)
            for set in values("--set", "tuning") {
                var items = cases(set)
                if let category = value("--category") { items = items.filter { $0.category == category } }
                for variant in variants {
                    var rows: [Row] = []
                    for item in items {
                        guard let row = await row(item, variant, model, modelID) else { print("no model: \(model.models.polish)"); return false }
                        rows.append(row)
                    }
                    report(rows, title: "\(set), \(variant.style.rawValue), \(variant.name), \((modelID as NSString).lastPathComponent)", verbose: arguments.contains("--verbose"))
                }
            }
        }
        return true
    }

    @MainActor
    private static func row(_ item: CleanupSample.Case, _ variant: Variant, _ model: AppModel, _ modelID: String) async -> Row? {
        let arguments = CommandLine.arguments
        var plan = variant.plan
        let kind = arguments.contains("--app") ? item.app.flatMap { AppKind(rawValue: $0 == "agent" ? "assistant" : $0) } : nil
        plan.appLine = CleanupApps.line(for: kind)
        // Harder than in the app: every word on the list, whether it sounds like something said or not.
        let offered = item.dictionary + item.screen
        let glossary = offered.filter { line in !item.notMeant.contains { $0.wanted == CleanupGuard.plainTerm(line) } }
        // As in the app: spoken forms first ("new line"), then what was taken back.
        let forms = SpokenForms.apply(item.raw, place: ["terminal", "agent"].contains(item.app) ? .code : .prose)
        let said = variant.isOld ? item.raw : CleanupPieces.withoutTakenBack(forms.text)
        let request = CleanupRequest(
            text: said, glossary: glossary, style: variant.style,
            examples: arguments.contains("--no-habits") ? [] : item.usableHabits)
        var parts = Cleaner.parts(said, size: plan.pieceWords, first: plan.firstWords)
        for index in parts.indices {
            parts[index].glossary = glossary
            parts[index].known = .init(names: English.names(in: parts[index].text), notMeant: item.notMeant)
            if !variant.isOld { parts[index].kept = forms.kept.filter(parts[index].text.contains) }
        }
        for attempt in 0..<2 {
            let outcome = variant.isOld ? await three(request, model.cleaner) : await model.cleaner.run(request, parts, plan)
            if outcome.refusal == .notLoaded {
                let loaded = await model.cleaner.loadedModelID
                guard attempt == 0, loaded != modelID, await load(model, modelID) else { return nil }
                continue
            }
            let text = outcome.text
            var row = Row(item: item, output: text, mark: mark(text, item, style: variant.style), seconds: outcome.seconds)
            row.reason = outcome.refusal?.rawValue ?? (outcome.wasSkipped ? "skipped" : outcome.refusedPieces > 0 ? "piece refused" : nil)
            row.findings = outcome.findings
            row.isMended = outcome.mended > 0 && outcome.restored == 0
            if !outcome.findings.isEmpty { row.before = mark(outcome.unguarded, item, style: variant.style) }
            return row
        }
        return nil
    }

    @MainActor
    private static func load(_ model: AppModel, _ id: String) async -> Bool {
        model.settings.polishModelID = id
        await model.cleaner.unload()
        await model.loadPolishModel()
        return model.models.polish == .ready
    }

    /// What 0.3.0 did, kept on disk per dictation.
    private static func three(_ request: CleanupRequest, _ cleaner: Cleaner) async -> CleanupOutcome {
        let key = "3.0" + (await cleaner.replayModel) + request.style.rawValue + request.glossary.joined(separator: "|") + request.text
        if let known = replay(key) { return CleanupOutcome(text: known.text, refusal: known.isCutOff ? .failed : nil, seconds: known.seconds) }
        guard await cleaner.container != nil else { return CleanupOutcome(text: request.text, refusal: .notLoaded) }
        let started = Date()
        let text = try? await cleaner.clean(request).get()
        let writing = CleanupWriting(text: text ?? request.text, isCutOff: text == nil, seconds: Date().timeIntervalSince(started))
        record(key, writing)
        return CleanupOutcome(text: writing.text, refusal: writing.isCutOff ? .failed : nil, seconds: writing.seconds)
    }

    /// Lets another benchmark use what the model has written before.
    @MainActor
    static func replays(_ model: AppModel) async {
        try? FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        await model.cleaner.setReplay(model.settings.polishModelID, replay: replay, record: record)
    }

    private static func file(_ key: String) -> URL {
        cacheFolder.appendingPathComponent(SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    @Sendable private static func replay(_ key: String) -> CleanupWriting? {
        guard !CommandLine.arguments.contains("--fresh"), let data = try? Data(contentsOf: file(key)) else { return nil }
        return try? JSONDecoder().decode(CleanupWriting.self, from: data)
    }

    @Sendable private static func record(_ key: String, _ writing: CleanupWriting) {
        try? JSONEncoder().encode(writing).write(to: file(key))
    }

    // MARK: Report

    static func report(_ rows: [Row], title: String, verbose: Bool) {
        func share(_ count: Int, _ of: Int) -> String { of == 0 ? "-" : "\(count) of \(of) (\(Int((Double(count) / Double(of) * 100).rounded()))%)" }
        print("\n\(title): \(rows.count) dictations")
        for row in rows where verbose || !row.mark.isReady {
            print("\(row.mark.harm.isEmpty ? (row.mark.isReady ? "ready" : "rough") : "HARM ") \(row.item.id) \(row.item.category): \((row.mark.harm + row.mark.rough).joined(separator: "; "))"
                + (row.reason.map { " [\($0)]" } ?? "") + (row.findings.isEmpty ? "" : " [guard: \(row.findings.map { "\($0.reason.rawValue) \($0.words)" }.joined(separator: ", "))]"))
            if row.item.raw.count < 1_500 { print("    said \(row.item.raw)\n    got  \(row.output.replacingOccurrences(of: "\n", with: "\\n"))") }
        }
        print("")
        let groups = Dictionary(grouping: rows) { $0.item.category }
        for (name, group) in groups.sorted(by: { $0.key < $1.key }) {
            print(name.padding(toLength: 12, withPad: " ", startingAt: 0)
                + " no harm \(share(group.filter { $0.mark.harm.isEmpty }.count, group.count)), ready \(share(group.filter(\.mark.isReady).count, group.count))")
        }
        let clean = rows.filter { $0.item.raw == $0.item.gold || $0.item.category == "clean" }
        func bare(_ text: String) -> String { text.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
        print("NO HARM  \(share(rows.filter { $0.mark.harm.isEmpty }.count, rows.count))")
        print("READY    \(share(rows.filter(\.mark.isReady).count, rows.count))")
        print("already clean, left alone to the letter: \(share(clean.filter { bare($0.output) == bare($0.item.raw) }.count, clean.count))")
        print("words that should go and went: \(share(rows.reduce(0) { $0 + $1.mark.went }, rows.reduce(0) { $0 + $1.mark.toGo }))")
        let refused = Dictionary(grouping: rows.compactMap(\.reason)) { $0 }.mapValues(\.count)
        print("refused: \(refused.isEmpty ? "none" : refused.map { "\($0.key) \($0.value)" }.sorted().joined(separator: ", "))")
        let guarded = rows.filter { !$0.findings.isEmpty }
        if !guarded.isEmpty {
            let good = guarded.filter { $0.before?.harm.isEmpty == true }
            let caught = guarded.filter { $0.before?.harm.isEmpty == false && $0.mark.harm.isEmpty }
            print("guard: \(guarded.count) touched (\(guarded.filter(\.isMended).count) only mended, of which \(guarded.filter { $0.isMended && $0.mark.isReady }.count) ready), \(caught.count) harmful edits undone, \(good.count) good edits touched (\(good.map(\.item.id).joined(separator: " ")))")
        }
        let times = rows.map(\.seconds).filter { $0 > 0 }.sorted()
        if !times.isEmpty { print(String(format: "time: median %.2f s, slowest tenth %.2f s", times[times.count / 2], times[min(times.count - 1, times.count * 9 / 10)])) }
        fflush(stdout)
    }
}
