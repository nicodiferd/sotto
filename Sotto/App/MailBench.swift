import Foundation

/// Whether learning from sent mail helps, on made-up people:
///
///     Sotto --selftest --bench mail --step names --split tuning|final    names and words heard right (speech model)
///     Sotto --selftest --bench mail --step style --split tuning|final    mails set the owner's way (cleanup model)
///
/// Tuning is Nora. Final is Anselm and Jo: never change a rule for them.
@MainActor
enum MailBench {
    static func run(_ model: AppModel, _ step: String, _ split: String) async -> Int32 {
        if step == "read" { return await read(SelfTest.argument(after: "--file") ?? "") }
        let people = split == "final" ? [MailSample.anselm, MailSample.jo] : [MailSample.nora]
        var found: [String: MailMiner.Findings] = [:]
        for person in MailSample.people { found[person.id] = await MailTests.learn(person, Paths.root)?.0 }
        guard found.count == 3 else { return 1 }
        if step == "try" { return await tryIt(model, MailSample.nora, found) }
        return step == "names" ? await names(model, people, found, split) : await style(model, people, found, split)
    }

    private static func ticked(_ found: MailMiner.Findings?) -> [VocabularyTerm] {
        found.map { found in MailMiner.terms(people: found.people.filter(\.isTicked), words: found.words.filter(\.isTicked)) } ?? []
    }

    // MARK: The parser

    /// `--step read --file <public mbox>`: how long a file takes, and what the
    /// parser makes of mail from many programs. For public archives only.
    private static func read(_ path: String) async -> Int32 {
        do {
            var started = Date()
            func seconds() -> String { defer { started = Date() }; return String(format: "%.1f s", Date().timeIntervalSince(started)) }
            let found = try MailFile.find([URL(fileURLWithPath: path)])
            var (count, noText, odd, unread, noDate, quoted) = (0, 0, 0, 0, 0, 0)
            try MailFile.read(found) { data in
                count += 1
                let mail = MailMessage(data)
                if mail.from == nil { unread += 1 }
                if mail.date == nil { noDate += 1 }
                guard let text = mail.text()?.text else { noText += 1; return }
                if text.contains("\u{FFFD}") || text.contains("=?") || text.range(of: #"=[0-9A-F]{2}=[0-9A-F]{2}"#, options: .regularExpression) != nil { odd += 1 }
                let own = MailOwn.text(text, own: [])
                if own.range(of: #"(?m)^>|(?:wrote|schrieb|écrit)\s*:\s*$|^-+\s*Original Message"#, options: .regularExpression) != nil {
                    quoted += 1
                    if CommandLine.arguments.contains("--verbose") { print("QUOTE LEFT: \(own.suffix(160).replacingOccurrences(of: "\n", with: "/"))") }
                }
            }
            print("\(found.bytes / 1_000_000) MB, \(count) mails, parsed in \(seconds()): without a sender \(unread), a date \(noDate), a text \(noText); odd letters \(odd), a quote left \(quoted)")
            let senders = try MailMiner.senders(found)
            print("\(senders.count) senders in \(seconds())")
            guard let first = senders.max(by: { $0.count < $1.count }) else { return 1 }
            let read = try MailMiner.read(found, senders: [first])
            print("the most frequent one: \(read.mails.count) mails in \(seconds()), \(read.skipped)")
            let all = await MailMiner.find(read, existing: [])
            print("\(all.headline), in \(seconds())")
            return 0
        } catch {
            print(error.localizedDescription)
            return 1
        }
    }

    // MARK: Names

    private static func names(_ model: AppModel, _ people: [MailSample.Person], _ found: [String: MailMiner.Findings], _ split: String) async -> Int32 {
        await model.loadSpeechModel()
        guard model.models.speech == .ready else {
            print("the speech model is not there: \(model.models.speech)")
            return 1
        }
        model.settings.cleanupEnabled = false
        await model.changeSpeechModel()
        let tools = DictationTools(store: model.store, settings: model.settings, models: model.models, transcriber: model.transcriber, cleaner: model.cleaner)
        let base = PersonalSample.directory.map { VocabularyTerm(text: $0, fixCase: !English.isEveryday($0)) }
        var clips: [Bench.Clip] = []
        for voice in PersonalBench.voices[split] ?? [] {
            for person in people {
                for (index, text) in person.spoken.enumerated() {
                    clips.append(.init(id: "\(person.id)-\(voice)-\(index)", set: "names", split: person.id, audio: voice, given: text, wanted: text.replacingOccurrences(of: "Doctor", with: "Dr.")))
                }
            }
            for (index, text) in (PersonalSample.ordinary(split) + PersonalReviewTests.ordinary.prefix(30)).enumerated() {
                clips.append(.init(id: "plain-\(voice)-\(index)", set: "plain", split: people[index % people.count].id, audio: voice, given: text, wanted: text))
            }
        }
        func hear(_ clip: Bench.Clip, _ more: [VocabularyTerm]) async throws -> String {
            let store = model.store
            if Set(store.terms.map(\.key)) != Set((base + more).map(\.key)) {
                store.deleteTerms(Set(store.terms.map(\.id)))
                store.saveTerms(base + more)
            }
            var draft = Draft(id: clip.id, samples: try await PersonalBench.speech(clip.given ?? "", clip.audio ?? ""))
            draft.context.appKind = .mail
            draft = await HearStep.run(draft, tools)
            draft = await SpokenFormsStep.run(draft, tools)
            return await DirectoryStep.run(draft, tools).text
        }
        let next = ["nora": "jo", "jo": "anselm", "anselm": "nora"]
        let version = SelfTest.argument(after: "--as") ?? "1"
        // The names in the sentences, whoever they belong to.
        func belongs(_ clip: Bench.Clip) -> Set<String> {
            guard let person = MailSample.people.first(where: { $0.id == clip.split }) else { return [] }
            let all = person.contacts.flatMap { ($0.name + " " + $0.called).split(separator: " ").map(String.init) } + person.words
            return Set(all.filter { !["Ms.", "Mr.", "Dr."].contains($0) })
        }
        var shown: [String: [String]] = [:]
        await Bench.run("mail names \(split)", clips: clips, variants: [
            .init(name: "without \(version)") { try await hear($0, []) },
            .init(name: "learned \(version)") { try await hear($0, ticked(found[$0.split ?? ""])) },
            .init(name: "whole names only \(version)") { try await hear($0, ticked(found[$0.split ?? ""]).filter { $0.note.isEmpty }) },
            .init(name: "somebody else's \(version)") { try await hear($0, ticked(found[next[$0.split ?? ""] ?? ""])) },
        ]) { clip, output in
            let own = belongs(clip)
            let (wanted, got) = (PersonalBench.tokens(clip.wanted ?? ""), PersonalBench.tokens(output))
            let names = clip.set == "names" ? wanted.filter(own.contains) : []
            let missed = names.filter { !got.contains($0) }
            if !missed.isEmpty { shown[clip.wanted ?? "", default: []].append(output) }
            let plain = wanted.filter { !own.contains($0) }.map { $0.lowercased() }
            let heard = got.map { $0.lowercased() }
            let all = Set(MailSample.people.flatMap { $0.contacts.flatMap { ($0.name + " " + $0.called).split(separator: " ").map(String.init) } + $0.words })
            let made = got.filter { all.contains($0) && !wanted.contains($0) }
            if clip.set == "plain", !made.isEmpty { shown["PLAIN " + (clip.wanted ?? ""), default: []].append(output) }
            var result: [String: Bench.Tally] = [
                "ordinary words": .init(wrong: Double(plain.filter { !heard.contains($0) }.count), of: Double(plain.count)),
                "names nobody said": .init(wrong: Double(made.count), of: Double(wanted.count)),
            ]
            if !names.isEmpty { result["names"] = .init(wrong: Double(missed.count), of: Double(names.count)) }
            return result
        }
        PersonalBench.show(shown)
        return 0
    }

    // MARK: Style

    /// What Try It shows after learning, with the real cleanup model.
    private static func tryIt(_ model: AppModel, _ person: MailSample.Person, _ found: [String: MailMiner.Findings]) async -> Int32 {
        await model.loadPolishModel()
        guard model.models.polish == .ready, let found = found[person.id] else { return 1 }
        model.settings.cleanupEnabled = true
        model.store.personal.take(found, people: found.people, words: found.words, habits: Set(found.style.kinds))
        let result = await MailCheck.run(DictationTools(store: model.store, settings: model.settings, models: model.models, transcriber: model.transcriber, cleaner: model.cleaner))
        result.mails.forEach { print("- \($0.before)\n+ \($0.after)\n") }
        return 0
    }

    /// Short sentences of their own, as examples: no names, no numbers, nothing private.
    static func examples(_ person: MailSample.Person) -> [String] {
        guard let found = try? MailFile.find([Paths.root.appendingPathComponent(person.id + ".mbox")]), let senders = try? MailMiner.senders(found),
            let read = try? MailMiner.read(found, senders: senders.filter(\.isLikely)) else { return [] }
        return read.mails.filter { $0.language == "en" }.flatMap { MailPrivate.open($0.text, subject: $0.subject) }.filter { text in
            (6...16).contains(text.wordCount) && !text.contains(where: \.isNumber) && VocabularyMiner.tokens(in: text).allSatisfy { ($0.startsSentence || $0.word == "I" || $0.word == $0.word.lowercased()) && English.isPlain($0.word) }
        }.enumerated().filter { $0.offset % 37 == 0 }.prefix(3).map(\.element)
    }

    private static func style(_ model: AppModel, _ people: [MailSample.Person], _ found: [String: MailMiner.Findings], _ split: String) async -> Int32 {
        if let id = SelfTest.argument(after: "--model") { model.settings.polishModelID = id }
        await model.loadPolishModel()
        guard model.models.polish == .ready else {
            print("the cleanup model is not there: \(model.models.polish)")
            return 1
        }
        let (settings, personal) = (model.settings, model.store.personal)
        settings.cleanupEnabled = true
        let tools = DictationTools(store: model.store, settings: settings, models: model.models, transcriber: model.transcriber, cleaner: model.cleaner)
        let clips = people.flatMap { person in
            person.mails.enumerated().map { Bench.Clip(id: "\(person.id)-\($0.offset)", split: person.id, given: $0.element.said, wanted: $0.element.wanted) }
        }
        enum Way { case without, wishes, examples, rule, both }
        let samples = Dictionary(uniqueKeysWithValues: people.map { ($0.id, examples($0)) })
        for (id, list) in samples { print("examples of \(id): \(list)") }
        func clean(_ clip: Bench.Clip, _ way: Way) async -> String {
            let person = clip.split ?? ""
            guard let found = found[person] else { return "" }
            if model.store.terms.first?.id == nil || !model.store.terms.contains(where: { $0.text == found.people.first?.name }) {
                model.store.deleteTerms(Set(model.store.terms.map(\.id)))
                model.store.saveTerms(ticked(found))
            }
            var lines = way == .wishes || way == .both || way == .examples ? found.habits.map(\.line) : []
            if way == .examples { lines = ["The speaker writes mail like these sentences. Only the way of writing counts, never copy a word: " + (samples[person] ?? []).joined(separator: " ")] }
            settings.setOn(.aboutMe, !lines.isEmpty)
            personal.setAbout(.writing, lines.joined(separator: "\n"))
            settings.setOn(.mailStyle, way == .rule || way == .both)
            var learned = MailLearned()
            (learned.style, learned.own) = (found.style, found.own.sorted())
            personal.setMail(learned)
            var draft = Draft(id: clip.id)
            draft.heard = clip.given ?? ""
            draft.context.appKind = .mail
            draft.context.bundleID = "com.apple.mail"
            draft.context.profile = AppGroup.mail.start
            return await PersonalStep.cleanup(draft, tools).text
        }
        let version = SelfTest.argument(after: "--as") ?? "1"
        await Bench.run("mail style \(split)", clips: clips, variants: [
            .init(name: "without \(version)") { await clean($0, .without) },
            .init(name: "lines to the model \(version)") { await clean($0, .wishes) },
            .init(name: "own sentences \(version)") { await clean($0, .examples) },
            .init(name: "by rule \(version)") { await clean($0, .rule) },
            .init(name: "both \(version)") { await clean($0, .both) },
        ]) { clip, output in
            let wanted = clip.wanted ?? ""
            if CommandLine.arguments.contains("--verbose") { print("\(output == wanted ? "same" : "    ") \(output.replacingOccurrences(of: "\n", with: "/"))") }
            // Letters to type or delete until it is as they would have written it.
            func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{2019}", with: "'") }
            let changes = VocabularyText.editDistance(plain(output), plain(wanted))
            // After which word a line ends.
            func breaks(_ text: String) -> Set<Int> {
                var (count, result) = (0, Set<Int>())
                for line in text.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    count += Snippets.words(MailForms.long(line)).count
                    result.insert(count)
                }
                return result.subtracting([count])
            }
            let (own, theirs) = (breaks(output), breaks(wanted))
            let said = Set(Snippets.words(MailForms.long(wanted)).filter { $0.count >= 4 }), got = Set(Snippets.words(MailForms.long(output)))
            return [
                "letters to change": .init(wrong: Double(changes), of: Double(wanted.count)),
                "line breaks": .init(wrong: Double(own.symmetricDifference(theirs).count), of: Double(max(1, own.union(theirs).count))),
                "not ready to send": .init(wrong: plain(output) == plain(wanted) ? 0 : 1, of: 1),
                "words lost": .init(wrong: Double(said.subtracting(got).count), of: Double(said.count)),
            ]
        }
        return 0
    }
}
