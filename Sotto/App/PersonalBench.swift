import Foundation

/// How much the owner's own context helps, on made-up projects and meetings
/// spoken by several macOS voices: `--selftest --bench personal [--split
/// tuning|final]` for hearing, `--bench about` for the texts about the owner.
@MainActor
enum PersonalBench {
    static let voices = ["tuning": ["Samantha", "Daniel", "Karen"], "final": ["Rishi", "Moira", "Tessa"]]

    static func run(_ model: AppModel, _ split: String) async -> Int32 {
        await model.loadSpeechModel()
        guard model.models.speech == .ready else {
            print("the speech model is not there: \(model.models.speech)")
            return 1
        }
        model.settings.cleanupEnabled = false
        await model.changeSpeechModel()
        let tools = DictationTools(store: model.store, settings: model.settings, models: model.models, transcriber: model.transcriber, cleaner: model.cleaner)
        // The names of Directory words have to live with other words around.
        model.store.saveTerms(PersonalSample.directory.map { VocabularyTerm(text: $0, fixCase: !English.isEveryday($0)) })
        await projects(model, tools, split)
        await meetings(model, tools, split)
        return 0
    }

    static func speech(_ text: String, _ voice: String) async throws -> [Float] {
        let folder = Bench.root.appendingPathComponent("personal/audio", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = voice + "-" + String(text.lowercased().map { $0.isLetter ? $0 : "-" }.prefix(70)) + "-\(text.count)"
        let file = folder.appendingPathComponent(name + ".aiff")
        if !FileManager.default.fileExists(atPath: file.path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = ["-v", voice, "-o", file.path, text]
            try process.run()
            process.waitUntilExit()
        }
        return try SelfTest.loadAudio(file)
    }

    private static func projects(_ model: AppModel, _ tools: DictationTools, _ split: String) async {
        let samples = PersonalSample.projects(split)
        var words: [ProjectWords] = []
        // A real project has hundreds of types, most of them made of everyday words.
        for sample in samples {
            var raw = sample.raw
            raw.types += PersonalReviewTests.crowd.filter { !raw.types.contains($0) }
            words.append(await ProjectReader.words(raw))
        }
        // What a full window shows: forty unusual words that nobody says.
        let screen = (0..<40).map { ["Zorv", "Plim", "Krass", "Woden"][$0 % 4] + ["ika", "ello", "umbra", "istan", "orp", "eth", "ania", "ulo", "ingen", "ast"][$0 / 4] }
        for (sample, words) in zip(samples, words) { print("\(sample.name) listens for: \(words.listen.joined(separator: ", "))") }
        var clips: [Bench.Clip] = []
        for voice in voices[split] ?? [] {
            for (place, sample) in samples.enumerated() {
                for (index, line) in sample.sentences.enumerated() {
                    let parts = line.split(separator: "|").map(String.init)
                    clips.append(.init(id: "\(split)-\(voice)-\(place)-\(index)", set: "names", split: "\(place)", audio: voice, given: parts[0], wanted: parts[1]))
                }
            }
            for (index, text) in (PersonalSample.ordinary(split) + PersonalReviewTests.ordinary).enumerated() {
                clips.append(.init(id: "\(split)-\(voice)-plain-\(index)", set: "plain", split: "\(index % 2)", audio: voice, given: text, wanted: text))
            }
        }
        func hear(_ clip: Bench.Clip, _ project: ProjectWords?, least: Double = MeetingController.expectedChance, screen: [String] = []) async throws -> String {
            HearStep.expectedChance = least
            defer { HearStep.expectedChance = MeetingController.expectedChance }
            var draft = Draft(id: clip.id, samples: try await speech(clip.given ?? "", clip.audio ?? ""))
            draft.context.appKind = .terminal
            draft.context.projectWords = project
            draft.context.names = screen + (project?.listen ?? [])
            draft = await HearStep.run(draft, tools)
            draft = await SpokenFormsStep.run(draft, tools)
            return await DirectoryStep.run(draft, tools).text
        }
        let version = SelfTest.argument(after: "--as") ?? "1"
        let variants = [
            Bench.Variant(name: "no project \(version)") { try await hear($0, nil) },
            Bench.Variant(name: "right project \(version)") { try await hear($0, words[Int($0.split ?? "0") ?? 0]) },
            Bench.Variant(name: "right, full screen \(version)") { try await hear($0, words[Int($0.split ?? "0") ?? 0], screen: screen) },
            Bench.Variant(name: "wrong project \(version)") { try await hear($0, words[1 - (Int($0.split ?? "0") ?? 0)]) },
        ]
        let all = words.map { Set($0.listen.map(VocabularyText.key) + $0.names.values.map { VocabularyText.key($0.text) }) }.reduce(Set()) { $0.union($1) }
        var shown: [String: [String]] = [:]
        await Bench.run("personal words \(split)", clips: clips, variants: variants) { clip, output in
            let (wanted, got) = (tokens(clip.wanted ?? ""), tokens(output))
            var result: [String: Bench.Tally] = [:]
            if clip.set == "names" {
                // The words that differ from plain English in how they are written.
                let names = wanted.filter { all.contains(VocabularyText.key($0)) || $0.contains(".") }
                let missed = names.filter { !got.contains($0) }
                if !missed.isEmpty { shown[clip.wanted ?? "", default: []].append(output) }
                result["names"] = .init(wrong: Double(missed.count), of: Double(names.count))
                let listened = Set(words[Int(clip.split ?? "0") ?? 0].listen.map(VocabularyText.key))
                for (kind, belongs) in [
                    ("names, files", { (name: String) in name.contains(".") }), ("names, unusual", { listened.contains(VocabularyText.key($0)) }),
                    ("names, plain types", { !$0.contains(".") && !listened.contains(VocabularyText.key($0)) }),
                ] {
                    let own = names.filter(belongs)
                    if !own.isEmpty { result[kind] = .init(wrong: Double(own.filter(missed.contains).count), of: Double(own.count)) }
                }
            }
            let plain = wanted.filter { !all.contains(VocabularyText.key($0)) && !$0.contains(".") }.map { $0.lowercased() }
            let heard = got.map { $0.lowercased() }
            result["ordinary words"] = .init(wrong: Double(plain.filter { !heard.contains($0) }.count), of: Double(plain.count))
            // A project name nobody said.
            let made = got.filter { word in all.contains(VocabularyText.key(word)) && !wanted.contains { VocabularyText.key($0) == VocabularyText.key(word) } }
            result["names nobody said"] = .init(wrong: Double(made.count), of: Double(wanted.count))
            if clip.set == "plain", !made.isEmpty { shown["PLAIN " + (clip.wanted ?? ""), default: []].append(output) }
            return result
        }
        show(shown)
    }

    static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"")) }.map {
            $0.hasSuffix("'s") ? String($0.dropLast(2)) : $0
        }.filter { !$0.isEmpty }
    }

    private static func meetings(_ model: AppModel, _ tools: DictationTools, _ split: String) async {
        let calls = PersonalSample.calls(split)
        var clips: [Bench.Clip] = []
        for voice in voices[split] ?? [] {
            for (place, call) in calls.enumerated() {
                for (index, line) in call.lines.enumerated() {
                    clips.append(.init(id: "\(split)-\(voice)-call-\(place)-\(index)", split: "\(place)", audio: voice, given: line, wanted: line, terms: call.names))
                }
            }
            for (index, text) in PersonalSample.ordinary(split).enumerated() {
                clips.append(.init(id: "\(split)-\(voice)-plain-\(index)", split: "\(index % calls.count)", audio: voice, given: text, wanted: text, terms: []))
            }
        }
        func hear(_ clip: Bench.Clip, _ names: [String], least: Double = 1) async throws -> String {
            let finder = NameFinder(terms: Listening.heard(model.store, model.settings), extra: names)
            var heard = try await model.transcriber.hear(speech(clip.given ?? "", clip.audio ?? ""), names: finder)
            MeetingController.settle(&heard, expected: names, least: least)
            return heard.text
        }
        var shown: [String: [String]] = [:]
        func names(_ clip: Bench.Clip, wrong: Bool = false) -> [String] {
            let call = calls[((Int(clip.split ?? "0") ?? 0) + (wrong ? 1 : 0)) % calls.count]
            return MeetingController.namesToHear(people: call.people, usual: [], title: call.title)
        }
        let version = SelfTest.argument(after: "--as") ?? "1"
        await Bench.run("personal meetings \(split)", clips: clips, variants: [
            .init(name: "no names \(version)") { try await hear($0, []) },
            .init(name: "full names only \(version)") { try await hear($0, calls[Int($0.split ?? "0") ?? 0].people) },
            .init(name: "attendees and title \(version)") { try await hear($0, names($0)) },
            .init(name: "attendees at 0.3 \(version)") { try await hear($0, names($0), least: 0.3) },
            .init(name: "attendees at 0.2 \(version)") { try await hear($0, names($0), least: 0.2) },
            .init(name: "another's at 0.5 \(version)") { try await hear($0, names($0, wrong: true)) },
            .init(name: "another's at 0.3 \(version)") { try await hear($0, names($0, wrong: true), least: 0.3) },
            .init(name: "another's at 0.2 \(version)") { try await hear($0, names($0, wrong: true), least: 0.2) },
        ]) { clip, output in
            let (wanted, got) = (tokens(clip.wanted ?? ""), tokens(output))
            let names = wanted.filter { clip.terms?.contains($0) == true }
            let plain = wanted.filter { !names.contains($0) }
            if names.contains(where: { !got.contains($0) }) { shown[clip.wanted ?? "", default: []].append(output) }
            return [
                "names": .init(wrong: Double(names.filter { !got.contains($0) }.count), of: Double(names.count)),
                "ordinary words": .init(wrong: Double(plain.filter { word in !got.contains { $0.lowercased() == word.lowercased() } }.count), of: Double(plain.count)),
            ]
        }
        show(shown)
    }

    static func show(_ shown: [String: [String]]) {
        guard CommandLine.arguments.contains("--verbose") else { return }
        for (wanted, outputs) in shown.sorted(by: { $0.key < $1.key }) { print("\(wanted)\n    " + Set(outputs).sorted().joined(separator: "\n    ")) }
    }

    // MARK: Ordinary text

    /// `--bench project-names --repo <folder>`: how often the names of a real
    /// project get into text that has nothing to do with it. Public questions
    /// and meeting transcripts, as far as they are in the caches folder.
    static func ordinaryText(_ path: String) async -> Int32 {
        guard let repo = ProjectReader.repos(in: [URL(fileURLWithPath: path)]).first else {
            print("no project at \(path)")
            return 1
        }
        let words = await ProjectReader.words(await Task.detached { ProjectReader.read(repo) }.value)
        print("\(words.names.count) names, \(words.names.values.filter { $0.isPlain }.count) of them everyday words")
        var texts: [String] = []
        func collect(_ value: Any) {
            if let text = value as? String, text.wordCount >= 4 { texts.append(text) }
            (value as? [Any])?.forEach(collect)
            (value as? [String: Any])?.values.forEach(collect)
        }
        for file in ["disfl-qa/dev.json", "disfl-qa/test.json", "notes/ami.json"] {
            if let data = try? Data(contentsOf: Bench.root.appendingPathComponent(file)), let value = try? JSONSerialization.jsonObject(with: data) { collect(value) }
        }
        let (count, changed) = await Task.detached { () -> (Int, [String]) in
            (texts.reduce(0) { $0 + $1.wordCount }, texts.flatMap { text -> [String] in
                let result = words.apply(to: text)
                return result.kept.map { name in "\(name): \(result.text.range(of: name).map { String(result.text[..<$0.upperBound].suffix(80)) } ?? "")" }
            })
        }.value
        print("\(texts.count) texts, \(count) words, \(changed.count) names put in")
        changed.prefix(60).forEach { print("  " + $0) }
        return 0
    }

    // MARK: About me

    /// Cleanup with and without the lines about the owner: is a wish followed,
    /// and does anything get lost or added.
    static func about(_ model: AppModel, _ split: String) async -> Int32 {
        if let id = SelfTest.argument(after: "--model") { model.settings.polishModelID = id }
        await model.loadPolishModel()
        guard model.models.polish == .ready else {
            print("the cleanup model is not there: \(model.models.polish)")
            return 1
        }
        let wishes = PersonalSample.wishes(split)
        let clips = wishes.enumerated().map { Bench.Clip(id: "\(split)-\($0.offset)", set: $0.element.fact ? "fact" : "wish", given: $0.element.said, terms: [$0.element.line]) }
        // The way a dictation goes, guard included.
        let (settings, personal) = (model.settings, model.store.personal)
        settings.cleanupEnabled = true
        settings.setOn(.aboutMe, true)
        let tools = DictationTools(store: model.store, settings: settings, models: model.models, transcriber: model.transcriber, cleaner: model.cleaner)
        func clean(_ clip: Bench.Clip, _ about: [String]) async -> String {
            let isFact = clip.set == "fact"
            personal.setAbout(.working, isFact ? about.prefix(1).joined() : "")
            personal.setAbout(.writing, about.dropFirst(isFact ? 1 : 0).joined(separator: "\n"))
            var draft = Draft(id: clip.id)
            draft.heard = clip.given ?? ""
            draft = await PersonalStep.cleanup(draft, tools)
            return draft.cleaned ?? "REFUSED " + draft.text
        }
        let version = SelfTest.argument(after: "--as") ?? "1"
        // Three other wishes around it, as in real use.
        let others = ["Write numbers above ten as digits.", "Short sentences."]
        await Bench.run("about me \(split)", clips: clips, variants: [
            .init(name: "without \(version)") { await clean($0, []) },
            .init(name: "with \(version)") { await clean($0, ($0.terms ?? []) + others) },
        ]) { clip, output in
            guard let index = Int(clip.id.split(separator: "-").last ?? "") else { return [:] }
            let wish = wishes[index]
            let isFollowed = wish.isFollowed(output)
            if CommandLine.arguments.contains("--verbose") { print("\(isFollowed ? "ok  " : "MISS") \(wish.line) | \(output.replacingOccurrences(of: "\n", with: " / "))") }
            let (said, got) = (Snippets.words(wish.said).filter { $0.count >= 4 }, Set(Snippets.words(output)))
            let lost = said.filter { word in !wish.mayLose.contains(word) && !got.contains(word) }
            return [
                (wish.fact ? "fact not used" : "wish not followed"): .init(wrong: isFollowed ? 0 : 1, of: 1),
                "words lost": .init(wrong: Double(lost.count), of: Double(said.count)),
                "told and written out": .init(wrong: AboutMe.leaks(output, said: wish.said, told: [wish.line] + others) ? 1 : 0, of: 1),
                "refused": .init(wrong: output.hasPrefix("REFUSED") ? 1 : 0, of: 1),
            ]
        }
        return 0
    }
}
