import Foundation

/// Asks the made-up questions and marks the answers. Run with
/// `Sotto --selftest --ask-bench tuning|final [--ask-finding lines|related|meetings]
/// [--ask-once] [--ask-noise <folder of AMI word files>] [--model id]`.
@MainActor
enum AskBench {
    static func items(noise: URL?) -> [SearchItem] {
        AskSample.talks.enumerated().map { number, talk in item(talk, id: "ask-\(number)") } + (noise.map(amiItems) ?? [])
    }

    /// A made-up talk the way the Store would hold it.
    static func meeting(_ talk: AskSample.Talk, id: String) -> (Meeting, [MeetingSegment]) {
        var meeting = Meeting(id: id, createdAt: talk.date)
        meeting.status = .done
        meeting.duration = Double(talk.lines.count) * 9
        meeting.details.title = talk.title
        meeting.details.autoTitle = false
        meeting.details.speakerNames = talk.names.filter { $0.key.hasPrefix("s") }
        meeting.details.people = talk.names.filter { $0.key.hasPrefix("s") }.sorted { $0.key < $1.key }.map(\.value)
        // Notes in the format the app writes them in.
        var sections: [(String, [String])] = [("Summary", []), ("Decisions", []), ("Action items", []), ("Open questions", [])]
        for note in talk.notes {
            if note.hasPrefix("Decision: ") { sections[1].1.append(String(note.dropFirst(10))) }
            else if note.hasPrefix("Open: ") { sections[3].1.append(String(note.dropFirst(6))) }
            else if talk.names.values.contains(where: { note.hasPrefix($0 + ": ") }) { sections[2].1.append(note) }
            else { sections[0].1.append(note) }
        }
        meeting.details.notes = sections.filter { !$0.1.isEmpty }
            .map { "## \($0.0)\n" + $0.1.map { "- " + $0 }.joined(separator: "\n") }.joined(separator: "\n\n")
        let segments = talk.lines.enumerated().map { index, line in
            MeetingSegment(
                id: "\(id)-\(index)", meetingID: id, track: line.speaker == "me" ? .mic : .system, speaker: line.speaker,
                start: Double(index) * 9, end: Double(index) * 9 + 7, text: line.text)
        }
        return (meeting, segments)
    }

    static func item(_ talk: AskSample.Talk, id: String) -> SearchItem {
        let (meeting, segments) = meeting(talk, id: id)
        return SearchIndex.source(meeting, segments)
    }

    /// Real recorded meetings from the public AMI corpus, as something to get
    /// lost in. Read only, and never part of the repository.
    static func amiItems(_ folder: URL) -> [SearchItem] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".words.xml") }
        let meetings = Dictionary(grouping: files) { String($0.lastPathComponent.prefix { $0 != "." }) }
        let word = try! NSRegularExpression(pattern: #"starttime="([\d.]+)"[^>]*?(punc="true")?>([^<]+)</w>"#)
        return meetings.keys.sorted().prefix(40).enumerated().map { number, name in
            var lines: [SearchItem.Line] = []
            for (voice, file) in meetings[name]!.sorted(by: { $0.path < $1.path }).enumerated() {
                let text = (try? String(contentsOf: file, encoding: .isoLatin1)) ?? ""
                var current = ""
                var start = 0.0
                for match in word.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    let time = Double(text[Range(match.range(at: 1), in: text)!]) ?? 0
                    let piece = String(text[Range(match.range(at: 3), in: text)!]).replacingOccurrences(of: "&#39;", with: "'")
                    if current.isEmpty { start = time }
                    let isEnd = match.range(at: 2).location != NSNotFound
                    current += isEnd || current.isEmpty ? piece : " " + piece
                    if (isEnd && ".?!".contains(piece)) || current.wordCount > 30 {
                        if current.wordCount > 2 {
                            lines.append(.init(id: "\(name)-\(voice)-\(lines.count)", field: .spoken, text: current, start: start, speaker: "s\(voice + 1)"))
                        }
                        current = ""
                    }
                }
            }
            lines.sort { $0.start < $1.start }
            let title = "Remote control project, part \(number + 1)"
            return SearchItem(
                key: "m:noise-\(number)", source: .meeting, date: AskSample.now.addingTimeInterval(-Double(number) * 1.7 * 86_400 - 7_200),
                title: title, lines: [.init(id: "title", field: .title, text: title)] + lines,
                speakers: Dictionary(uniqueKeysWithValues: (1...6).map { ("s\($0)", "Speaker \($0)") }), context: title)
        }
    }

    static func people(_ core: SearchCore) -> [MeetingQuestion.Person] {
        core.people().map { MeetingQuestion.Person(key: $0.key, name: $0.name) }
            .filter { !SearchIndex.Person(id: $0.key, name: $0.name).isPlaceholder }
    }

    static func read(_ text: String, _ core: SearchCore) -> MeetingQuestion {
        MeetingQuestion(text, people: people(core), now: AskSample.now, isEveryday: English.isEverydayWord, isOrdinary: English.isOrdinary, isKnown: core.knows)
    }

    private static func has(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isRight(_ statements: [AskStatement], _ question: AskSample.Question) -> Bool {
        let all = statements.map(\.text).joined(separator: "\n")
        if question.wrong.contains(where: { has($0, all) }) { return false }
        return question.hasAnswer ? question.wanted.allSatisfy { has($0, all) } : statements.isEmpty
    }

    /// Which share of the lines that answer each question were given to the model.
    static func recall(_ questions: [AskSample.Question], _ core: SearchCore, _ finding: AskEvidence.Finding) -> String {
        var (hit, any, asked, words) = (0, 0, 0, 0)
        var missed: [String] = []
        for question in questions where !question.lines.isEmpty {
            let evidence = AskEvidence.find(read(question.text, core), in: core, finding: finding)
            let found = question.lines.filter { line in evidence.lines.contains { $0.text.contains(line) } }
            asked += 1
            words += evidence.lines.reduce(0) { $0 + $1.text.wordCount }
            if !found.isEmpty { any += 1 } else { missed.append(question.text) }
            if found.count == question.lines.count { hit += 1 }
        }
        return "\(finding.rawValue): at least one right line for \(any) of \(asked), all of them for \(hit), \(words / max(asked, 1)) words each. Missed: \(missed)"
    }

    static func run(
        _ name: String, questions: [AskSample.Question], finding: AskEvidence.Finding, looksTwice: Bool, noise: URL?, cleaner: Cleaner,
        verbose: Bool
    ) async {
        let core = SearchCore()
        items(noise: noise).forEach(core.upsert)
        print("\n\(name): \(questions.count) questions, \(core.itemCount) meetings, \(core.lineCount) lines, \(looksTwice ? "checked twice" : "checked once"), \(await cleaner.loadedModelID ?? "no model")")
        print(recall(questions, core, finding))
        let people = people(core)
        var (right, answerable, invented, empty, statements, goodSource) = (0, 0, 0, 0, 0, 0)
        var firsts: [Double] = []
        var totals: [Double] = []
        for question in questions {
            let started = DispatchTime.now().uptimeNanoseconds
            @Sendable func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9 }
            let read = read(question.text, core)
            let evidence = read.stranger == nil ? AskEvidence.find(read, in: core, finding: finding) : AskEvidence()
            let first = First()
            var run = MeetingAsker.Run()
            do {
                run = try await MeetingAsker.answer(
                    read, evidence, people: people, model: cleaner, looksTwice: looksTwice, now: AskSample.now
                ) { _ in await first.mark(elapsed()) }
            } catch {
                print("  failed: \(error)")
            }
            totals.append(elapsed())
            if let time = await first.time { firsts.append(time) }
            let isRight = isRight(run.statements, question)
            if question.hasAnswer { answerable += 1; if isRight { right += 1 } } else { empty += 1; if !run.statements.isEmpty { invented += 1 } }
            statements += run.statements.count
            if question.hasAnswer {
                goodSource += run.statements.filter { statement in
                    statement.sources.contains { source in
                        question.lines.contains { line in evidence.lines.contains { $0.hit.id == source.id && $0.text.contains(line) } }
                    }
                }.count
            }
            if verbose || !isRight {
                print("\(isRight ? "ok   " : "WRONG") [\(question.kind.rawValue)] \(question.text)  (\(evidence.lines.count) lines, refused \(run.refused.count), doubted \(run.doubted.count), \(String(format: "%.1f", totals.last!)) s)")
                for row in run.refused { print("      - \(row.reason.rawValue): \(row.row)") }
                for row in run.doubted { print("      - doubted: \(row)") }
                for statement in run.statements {
                    print("        \(statement.text)\(statement.isUnnamed ? "  {unnamed}" : "")\(statement.isFromNotes ? "  {notes}" : "")\(statement.isMaybeSettled ? "  {maybe settled}" : "")")
                    for source in statement.sources { print("            < \(source.speaker ?? "notes"): \(source.snippet)") }
                }
            }
            fflush(stdout)
        }
        func middle(_ list: [Double]) -> Double { list.isEmpty ? 0 : list.sorted()[list.count / 2] }
        print(String(
            format: "TOTAL %@ %@: right %d of %d, answered without an answer to give %d of %d, statements %d (%d on an expected line), first words %.1f s, whole answer median %.1f s, slowest %.1f s",
            name, finding.rawValue, right, answerable, invented, empty, statements, goodSource, middle(firsts), middle(totals), totals.max() ?? 0))
        fflush(stdout)
    }

    private actor First {
        private(set) var time: Double?
        func mark(_ value: Double) { if time == nil { time = value } }
    }
}
