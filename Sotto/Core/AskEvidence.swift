import Foundation
import NaturalLanguage

/// The lines a question is answered from, chosen by the search index. The
/// model sees these and nothing else.
struct AskEvidence {
    struct Line {
        /// What the model calls it.
        var number: Int
        var hit: SearchHit
        var text: String
        /// Part of the notes: "Decisions", "Action items", "Open questions".
        var section: String?
        /// Someone whose name is not known.
        var isUnnamed: Bool
        /// Found by the question, not brought along by its neighbour.
        var isFound: Bool
        /// What was said right after it, which can settle a question or take a
        /// proposal back.
        var next: [(speaker: String, text: String)] = []
    }

    /// Ways to choose the lines, kept side by side so they can be compared.
    enum Finding: String, CaseIterable {
        /// The best lines and the ones around them.
        case lines
        /// The same, also looking for related words, with the notes that fit the question.
        case related
        /// The best meetings from start to end, as far as they fit.
        case meetings
    }

    var lines: [Line] = []
    /// The best matches first, to show when there is no answer.
    var closest: [SearchHit] = []

    /// The time in the question was read as its topic, since no meeting was then.
    var isTimeDropped = false

    /// Meetings where somebody talked to the model: their notes may say what it was told.
    var told = Set<String>()

    var isEmpty: Bool { lines.isEmpty }
    func line(_ number: Int) -> Line? { lines.first { $0.number == number } }

    static let sections: Set<String> = MeetingKind.headings.union(["summary", "decisions", "action items", "open questions"])

    /// About two thousand tokens with the instructions. With more the small model
    /// starts to drop the line numbers, and takes longer.
    static let wordLimit = 900

    static func find(
        _ asked: MeetingQuestion, in core: SearchCore, finding: Finding = .related, base: SearchFilter = SearchFilter(), doubts: [String: Set<String>] = [:]
    ) -> AskEvidence {
        var evidence = AskEvidence()
        // A task of the notes that the transcript does not bear out proves nothing. What was said about it is still here.
        func isDoubted(_ line: SearchCore.RankedLine) -> Bool {
            line.hit.field == .note && doubts[String(line.hit.item.dropFirst(2))]?.contains(line.text.trimmingCharacters(in: .whitespaces)) == true
        }
        var question = asked
        guard !question.isEmpty else { return evidence }
        // No meeting in "March": then March is what the question is about.
        if question.isTimeLoose, core.meetings(SearchFilter(from: question.from, to: question.to)).isEmpty {
            question.topic += question.withoutTime
            (question.from, question.to, question.time) = (nil, nil, nil)
            evidence.isTimeDropped = true
        }
        var filter = base
        filter.kind = nil
        filter.item = nil
        filter.onePerItem = false
        filter.source = .meeting
        if let from = question.from { filter.from = max(from, base.from ?? from) }
        if let to = question.to { filter.to = min(to, base.to ?? to) }
        if question.isLatest, let newest = latest(question, core, filter), let date = core.lines(of: newest).first?.hit.date {
            (filter.from, filter.to) = (date, date.addingTimeInterval(0.5))
            (question.from, question.to) = (filter.from, filter.to)
        }

        // The topic, then the people it names, then words that mean about the same.
        var wanted: [(unit: SearchQuery.Unit, weight: Double)] = question.topic.compactMap { word in
            SearchQuery(word + " ").units.first.map { ($0, 1) }
        }
        let topicCount = wanted.count
        wanted += question.others.compactMap { person in SearchQuery("\"\(person.name)\" ").units.first.map { ($0, 0.8) } }
        if finding == .related {
            for word in question.topic {
                for other in related(word) where !question.topic.contains(other) {
                    if let unit = SearchQuery(other + " ").units.first { wanted.append((unit, 0.35)) }
                }
            }
        }

        var everyone = filter
        everyone.person = nil
        var ranked = core.rank(wanted, filter: everyone, limit: 400).filter { !isDoubted($0) }
        // A title is no evidence, but it says what the whole meeting was about.
        let titled = ranked.filter { $0.hit.field == .title && $0.matched.contains { $0 < topicCount } }
        ranked.removeAll { $0.hit.field == .title || $0.hit.field == .people }
        let mine: Set<String>? = base.person.map { [$0] } ?? (question.speakers.isEmpty ? nil : Set(question.speakers.map(\.key)))
        func isMine(_ line: SearchCore.RankedLine) -> Bool {
            // Also a voice that may be theirs. What it says is then marked uncertain.
            mine == nil || [line.hit.speaker, line.hit.guess].contains { $0.map { mine!.contains(SearchText.nameKey($0)) } ?? false }
        }
        func namesMine(_ line: SearchCore.RankedLine) -> Bool { question.speakers.contains { names(line.text, $0) } }

        // Whole meetings, read once each.
        var read: [String: [SearchCore.RankedLine]] = [:]
        func meeting(_ key: String) -> [SearchCore.RankedLine] {
            if let known = read[key] { return known }
            read[key] = core.lines(of: key).filter { !isDoubted($0) }
            return read[key]!
        }

        var seeds: [(line: SearchCore.RankedLine, score: Double)] = []
        // "Which problems came up yesterday?": nobody said "problem", but
        // everything that was said yesterday may be one.
        // Nobody talked about it then, so the month may be the topic itself.
        if ranked.isEmpty, titled.isEmpty, question.isTimeLoose, !question.topic.isEmpty {
            var anytime = asked
            anytime.topic += asked.withoutTime
            (anytime.from, anytime.to, anytime.time, anytime.isTimeLoose) = (nil, nil, nil, false)
            var found = find(anytime, in: core, finding: finding, base: base, doubts: doubts)
            found.isTimeDropped = true
            return found
        }
        let isAboutTime = ranked.isEmpty && question.from != nil && question.speakers.isEmpty && question.others.isEmpty
        if wanted.isEmpty || isAboutTime {
            // Only a person, a time or "what is open": the newest meetings that fit.
            var meetings = 0
            for key in core.meetings(filter) where meetings < 12 {
                let fitting = meeting(key).filter { line in
                    line.hit.field == .spoken ? isMine(line) : line.hit.field == .note && (mine == nil || namesMine(line))
                }
                guard !fitting.isEmpty else { continue }
                meetings += 1
                for line in fitting {
                    // "I will" is a promise; small talk is not.
                    let isPromise = line.hit.field == .note || promises.contains { line.text.lowercased().contains($0) }
                    seeds.append((line, question.wish == .tasks && isPromise ? 3 : line.text.wordCount > 5 ? 1 : 0.5))
                }
            }
        } else {
            let best = ranked.first?.score ?? 0
            let strong = ranked.filter { $0.score >= best * 0.3 }
            for line in strong where isMine(line) { seeds.append((line, line.score)) }
            if mine != nil {
                // What they said while the topic was talked about counts, also without its words.
                for line in strong.prefix(60) where !isMine(line) && line.hit.field == .spoken
                    && line.matched.contains(where: { $0 < topicCount })
                {
                    let all = meeting(line.hit.item).filter { $0.hit.field == .spoken }
                    guard let at = all.firstIndex(where: { $0.hit.line == line.hit.line }) else { continue }
                    for index in max(0, at - 1)...min(all.count - 1, at + 1) where isMine(all[index]) {
                        seeds.append((all[index], line.score * 0.5))
                    }
                }
                // Notes that name them, such as what they took on.
                for line in strong where line.hit.field == .note && namesMine(line) {
                    seeds.append((line, line.score))
                }
            }
        }
        if finding != .lines, let top = titled.map(\.score).max() {
            for title in titled where title.score >= top * 0.6 {
                // "Hiring review" in the question and the title is as good as it gets.
                let share = Double(title.matched.filter { $0 < topicCount }.count) / Double(max(topicCount, 1))
                for line in meeting(title.hit.item) where line.hit.field == .spoken || (line.hit.field == .note && mine == nil) {
                    if isMine(line) { seeds.append((line, title.score * share * 0.8)) }
                }
            }
        }
        guard !seeds.isEmpty else {
            evidence.closest = ranked.prefix(8).map(\.hit)
            // Nothing at that time: the closest lines are from another time.
            if evidence.closest.isEmpty, question.from != nil || question.to != nil {
                var anytime = question
                (anytime.from, anytime.to, anytime.isLatest) = (nil, nil, false)
                evidence.closest = find(anytime, in: core, finding: finding, base: base, doubts: doubts).closest
            }
            return evidence
        }

        // Several meetings, so a later change of mind is seen.
        var chosen: [String: Set<String>] = [:]
        var found = Set<String>()
        var words = 0
        func add(_ line: SearchCore.RankedLine, found isFound: Bool) {
            guard line.hit.field == .spoken || line.hit.field == .note else { return }
            if isFound { found.insert(line.hit.id) }
            guard words < wordLimit, chosen[line.hit.item, default: []].insert(line.hit.line).inserted else { return }
            words += min(line.text.wordCount, 150) + 4
        }

        var order: [String] = []
        for seed in seeds.sorted(by: { $0.score > $1.score }) where !order.contains(seed.line.hit.item) { order.append(seed.line.hit.item) }

        if finding == .meetings {
            for key in order.prefix(4) { for line in meeting(key) { add(line, found: seeds.contains { $0.line.hit.id == line.hit.id }) } }
        } else {
            if finding == .related, mine == nil {
                // "Decisions" for what was decided, "Open questions" for what is open.
                let section = [MeetingQuestion.Wish.decided: "decisions", .open: "open questions", .tasks: "action items"][question.wish]
                if let section {
                    for key in order.prefix(4) {
                        var current = ""
                        for line in meeting(key) where line.hit.field == .note {
                            let title = line.text.lowercased()
                            if sections.contains(title) { current = title } else if current == section { add(line, found: false) }
                        }
                    }
                }
            }
            var perMeeting: [String: Int] = [:]
            var kept: [SearchCore.RankedLine] = []
            // Equal ones stay in the order they were found: newest meetings first.
            let best = seeds.enumerated().sorted { ($0.element.score, $1.offset) > ($1.element.score, $0.offset) }.map(\.element)
            for seed in best.prefix(400) where kept.count < 40 {
                // At most ten per meeting, so one long talk does not crowd out the rest.
                guard perMeeting[seed.line.hit.item, default: 0] < 10 else { continue }
                perMeeting[seed.line.hit.item, default: 0] += 1
                kept.append(seed.line)
                add(seed.line, found: true)
            }
            // Then what was said around them, the best ones first, as far as there is room.
            for line in kept where line.hit.field == .spoken {
                let all = meeting(line.hit.item).filter { $0.hit.field == .spoken }
                guard let at = all.firstIndex(where: { $0.hit.line == line.hit.line }) else { continue }
                for index in [at - 1, at + 1, at - 2, at + 2] where all.indices.contains(index) { add(all[index], found: false) }
            }
        }

        // In the order things happened, each meeting under its own heading.
        var meetings = chosen.keys.compactMap { key in read[key].map { (key, $0) } ?? (key, meeting(key)) }
        meetings.sort { ($0.1.first?.hit.date ?? .distantPast, $0.0) < ($1.1.first?.hit.date ?? .distantPast, $1.0) }
        for (key, all) in meetings {
            var section: String?
            let spoken = all.filter { $0.hit.field == .spoken }
            if all.contains(where: { $0.hit.field == .note && chosen[key]!.contains($0.hit.line) }), spoken.contains(where: { MeetingAsker.addressesModel($0.text) }) {
                evidence.told.insert(key)
            }
            let places = Dictionary(spoken.enumerated().map { ($1.hit.line, $0) }, uniquingKeysWith: { $1 })
            for line in all {
                if line.hit.field == .note, sections.contains(line.text.lowercased()) {
                    section = line.text
                    continue
                }
                guard chosen[key]!.contains(line.hit.line) else { continue }
                // What is only maybe theirs is nothing they took on.
                if question.wish == .tasks, !question.speakers.isEmpty, line.hit.speaker == SearchIndex.Person.someone { continue }
                evidence.lines.append(
                    Line(
                        number: evidence.lines.count + 1, hit: line.hit, text: cut(line.text),
                        section: line.hit.field == .note ? section : nil,
                        isUnnamed: line.hit.guess != nil || line.hit.speaker.map { SearchIndex.Person(id: "", name: $0).isPlaceholder } ?? false,
                        isFound: found.contains(line.hit.id),
                        next: places[line.hit.line].map { at in
                            spoken[(at + 1)...].prefix(2).map { ($0.hit.speaker ?? "", cut($0.text)) }
                        } ?? []))
            }
        }
        let byID = Dictionary(seeds.map { ($0.line.hit.id, $0) }, uniquingKeysWith: { $0.score > $1.score ? $0 : $1 })
        evidence.closest = byID.values.sorted { ($0.score, $1.line.hit.id) > ($1.score, $0.line.hit.id) }.prefix(8).map(\.line.hit)
        return evidence
    }

    private static let promises = ["i promise", "i will", "i'll", "i can", "let me", "i would", "i am going to", "i'm going to", "i take", "on me"]

    /// The newest meeting, of the ones with the people and the topic asked about.
    private static func latest(_ question: MeetingQuestion, _ core: SearchCore, _ filter: SearchFilter) -> String? {
        let all = core.meetings(filter)
        let people = question.speakers + question.others
        let topic = question.topic.compactMap { SearchQuery($0 + " ").units.first.map { ($0, 1.0) } }
        let about = topic.isEmpty ? nil : Set(core.rank(topic, filter: filter, limit: 2_000).map(\.hit.item))
        return all.first { key in
            if let about, !about.contains(key) { return false }
            return people.isEmpty || core.lines(of: key).contains { line in
                people.contains { person in line.hit.speaker.map(SearchText.nameKey) == person.key || (line.hit.field == .people && names(line.text, person)) }
            }
        } ?? all.first
    }

    static func names(_ text: String, _ person: MeetingQuestion.Person) -> Bool {
        let words = Set(SearchText.tokens(text).map(\.text))
        return ([person.name] + person.also).flatMap(SearchText.tokens).contains { !$0.joined && words.contains($0.text) }
    }

    /// One endless line would leave no room for any other.
    private static func cut(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        return words.count <= 150 ? text : words.prefix(150).joined(separator: " ")
    }

    /// Words that mean about the same, from the word list macOS ships.
    static func related(_ word: String) -> [String] {
        guard word.count >= 4, let embedding = NLEmbedding.wordEmbedding(for: .english) else { return [] }
        return embedding.neighbors(for: word, maximumCount: 5).filter { $0.1 < 0.95 }.map { SearchText.fold($0.0) }
            .filter { !$0.contains(" ") && !MeetingQuestion.idle.contains($0) }
    }
}
