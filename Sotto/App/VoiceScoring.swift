import Foundation

/// The comparison itself: every method on every situation, through the same
/// store and the same finishing steps a real meeting goes through.
extension VoiceEvaluation {
    struct Situation {
        var name: String
        var mic: String
        var call: String?
        /// Someone else shares the owner's microphone (`Entry.beside`).
        var shared = false
        /// Where people are first met, when that is another situation.
        var learnMic: String?
        var learnCall: String?
        static let all = [
            Situation(name: "call, headset", mic: "headset", call: "call"),
            Situation(name: "room, table mic", mic: "far-table", call: nil),
            Situation(name: "room, near mics", mic: "near-table", call: nil),
            Situation(name: "mixed", mic: "pair", call: "call-two", shared: true),
            Situation(name: "call on speakers", mic: "headset-leak", call: "call"),
            Situation(name: "met on a call, then in a room", mic: "far-table", call: nil, learnMic: "headset", learnCall: "call"),
        ]
        var files: [String] { [mic, call].compactMap { $0 } }

        func file(_ track: MeetingSegment.Track, first: Bool) -> String? {
            if first, let learnMic { return track == .mic ? learnMic : learnCall }
            return track == .mic ? mic : call
        }
    }

    enum Variant: String, CaseIterable {
        case today, prints, cadence, both

        var title: String {
            switch self {
            case .today: return "today"
            case .prints: return "voice prints"
            case .cadence: return "cadence only"
            case .both: return "prints + cadence"
            }
        }
    }

    // MARK: Hearing each recording once

    /// What the models heard in one recording, kept on disk between runs.
    struct HeardFile: Codable {
        var track: VoiceTrack
        var cadence: [Cadence]
        /// Seconds of work, without loading models.
        var listening: Double
        var measuring: Double
        var audio: Double
    }

    struct HeardBySource: Codable {
        var spans: [[Double]]
        var speakers: [String]
        var prints: [String: [Float]]
        var seconds: [String: Double]
        var working: Double
    }

    private static func cache(_ entry: Entry, _ name: String) -> URL {
        root.appendingPathComponent("cache/\(entry.id)/\(name).json")
    }

    private static func load<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private static func save<T: Encodable>(_ value: T, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url)
    }

    private static func segments(_ chunks: [HeardChunk], meeting: String, track: MeetingSegment.Track)
        -> [(MeetingSegment, [WordTime])]
    {
        chunks.map {
            (
                MeetingSegment(
                    id: UUID().uuidString, meetingID: meeting, track: track,
                    speaker: track == .mic ? MeetingSegment.me : MeetingSegment.them, start: $0.start, end: $0.end,
                    text: $0.text), $0.words
            )
        }
    }

    static func listenAll(_ model: AppModel) async -> Int32 {
        let separator = SpeakerSeparator()
        let old = SourceSeparator()
        let files = Array(Set(Situation.all.flatMap(\.files))).sorted()
        var failed = false
        // The first run of a model includes loading it; do that before the clock starts.
        _ = try? await separator.listen(to: [Float](repeating: 0.001, count: 16_000 * 12))
        for entry in entries() {
            for file in files {
                let new = cache(entry, file + ".heard")
                let before = cache(entry, file + ".source")
                let needsOld = Situation.all.contains { $0.call == file } && !FileManager.default.fileExists(atPath: before.path)
                let hasWords = FileManager.default.fileExists(atPath: wordsFile(entry, file).path)
                guard needsOld || !hasWords || !FileManager.default.fileExists(atPath: new.path) else { continue }
                do {
                    let samples = try audio(folder(entry).appendingPathComponent(file + ".wav"))
                    let chunks = try await heard(entry, file, samples: samples, model: model)
                    if !FileManager.default.fileExists(atPath: new.path) {
                        let started = Date()
                        let track = try await separator.listen(to: samples)
                        let listened = Date()
                        guard await separator.lastEngine == .nemotron else { throw SottoError.message("wrong engine") }
                        let parts = segments(chunks, meeting: entry.id, track: .mic)
                        var source = VoiceDecider.Source(
                            track: .mic, voices: track, segments: parts.map(\.0),
                            words: Dictionary(uniqueKeysWithValues: parts.map { ($0.0.id, $0.1) }))
                        source.measureCadence(samples)
                        try save(
                            HeardFile(
                                track: track, cadence: source.cadence.map { $0 ?? Cadence() },
                                listening: listened.timeIntervalSince(started),
                                measuring: Date().timeIntervalSince(listened), audio: Double(samples.count) / 16_000), new)
                    }
                    if needsOld {
                        let started = Date()
                        let voices = try await old.voices(in: samples, maxSpeakers: nil)
                        try save(
                            HeardBySource(
                                spans: voices.spans.map { [$0.start, $0.end] }, speakers: voices.spans.map(\.speaker),
                                prints: voices.prints, seconds: voices.seconds, working: Date().timeIntervalSince(started)),
                            before)
                    }
                    say("heard \(entry.id) \(file)")
                } catch {
                    failed = true
                    say("\(entry.id) \(file): \(error)")
                }
            }
        }
        return failed ? 1 : 0
    }

    // MARK: Scoring one transcript

    /// Pairs heard words with the reference: same word, nearest in time, within a second.
    static func whoSaid(_ heard: [(text: String, middle: Double)], _ reference: [SpokenWord]) -> [String?] {
        var places: [String: [Int]] = [:]
        for (index, word) in reference.enumerated() { places[VocabularyText.key(word.w), default: []].append(index) }
        var pairs: [(distance: Double, heard: Int, reference: Int)] = []
        for (index, word) in heard.enumerated() {
            for place in places[VocabularyText.key(word.text)] ?? [] {
                let distance = abs((reference[place].s + reference[place].e) / 2 - word.middle)
                if distance < 1 { pairs.append((distance, index, place)) }
            }
        }
        var result = [String?](repeating: nil, count: heard.count)
        var used = Set<Int>()
        for pair in pairs.sorted(by: { ($0.distance, $0.heard, $0.reference) < ($1.distance, $1.heard, $1.reference) })
        where result[pair.heard] == nil && !used.contains(pair.reference) {
            result[pair.heard] = reference[pair.reference].p
            used.insert(pair.reference)
        }
        return result
    }

    /// The most words that can be right when every speaker label stands for one person.
    static func bestAssignment(_ counts: [String: [String: Int]], people: [String]) -> Int {
        var best = [0: 0]
        for (_, row) in counts {
            var next = best
            for (mask, total) in best {
                for (index, person) in people.enumerated() where mask & (1 << index) == 0 {
                    let key = mask | (1 << index)
                    next[key] = max(next[key] ?? 0, total + (row[person] ?? 0))
                }
            }
            best = next
        }
        return best.values.max() ?? 0
    }

    struct Result {
        var meeting: String
        var group: String
        /// Share of words credited to the wrong person.
        var wrong = 0.0
        var heardPeople = 0
        var realPeople = 0
        /// Share of the words shown as "Me" that someone else said, and of the owner's words not shown as "Me".
        var notMine = 0.0
        var missedMine = 0.0
        /// Words said at the microphone but hidden as an echo, of all words said there.
        var hidden = 0.0
        /// People met before and named right, named wrong, left unnamed.
        var known = (right: 0, wrong: 0, none: 0, asked: 0)
        /// Strangers given someone's name, and rightly left unnamed.
        var strangers = (wrong: 0, none: 0, asked: 0)
        /// Share of words shown under a name (or "Me") that is not the speaker's.
        var wrongName = 0.0
        /// Lines marked as uncertain, all lines, and the marked ones that are really somebody else's.
        var marks = (lines: 0, all: 0, wrong: 0, words: 0, wrongWords: 0)
        /// Words on the wrong person that carry no mark, of the unmarked ones.
        var unmarked = (words: 0, wrong: 0)
        /// The user was asked which voice is theirs.
        var asked = false
    }

    // MARK: Running a method

    private static func isFirst(_ entry: Entry, in all: [Entry]) -> Bool {
        // Someone new holds the microphone: this is where names are learned.
        all.first { $0.group == entry.group && $0.owner == entry.owner }?.id == entry.id
    }

    static func ownerVoice(_ entry: Entry, all: [Entry], model: AppModel) async -> OwnerVoice {
        // Dictations from another session than the one being scored.
        guard let other = all.first(where: { $0.id != entry.id && $0.group == entry.group && $0.owner == entry.owner })
        else { return OwnerVoice() }
        let url = cache(other, "owner-voice")
        if let saved = load(OwnerVoice.self, url) { return saved }
        var owner = OwnerVoice()
        for file in other.dictations {
            guard let samples = try? audio(folder(other).appendingPathComponent(file)) else { continue }
            guard var sample = (try? await model.voices.soloPrint(samples)) ?? nil else { continue }
            // Sotto keeps no cadence from dictations; the comparison needs it to be fair to cadence.
            if let heard = try? await model.transcriber.hear(samples) {
                let turn = zip(WordTime.split(heard.text), heard.words).map { Cadence.Word(text: $0, start: $1.start, end: $1.end) }
                sample.cadence = Cadence.measure(
                    samples: samples, spans: [0..<Double(samples.count) / 16_000], turns: [turn])
            }
            owner.add(sample)
        }
        try? save(owner, url)
        return owner
    }

    static func applyTuning(_ model: AppModel) {
        // "scrap=0.45,ask=0": what a rule changes, one run with it and one without.
        for pair in (argument(after: "--tune") ?? "").split(separator: ",").map({ $0.split(separator: "=") }) where pair.count == 2 {
            let value = Double(pair[1]) ?? 0
            switch pair[0] {
            case "scrap": model.meetings.tuning.scrap = Float(value)
            case "ask": model.meetings.tuning.asksWhenShared = value > 0
            case "hint": model.meetings.tuning.hintAlike = Float(value)
            case "hintlead": model.meetings.tuning.hintLead = Float(value)
            case "small": model.meetings.tuning.smallSeconds = value
            case "steady": model.meetings.tuning.steady = Float(value)
            case "aside": model.meetings.tuning.asideShare = value
            default: say("Unknown setting \(pair[0])")
            }
        }
    }

    static func score(_ model: AppModel) async -> Int32 {
        let all = entries()
        let chosen = argument(after: "--situation")
        let variants = argument(after: "--variants").map { list in
            Variant.allCases.filter { list.contains($0.rawValue) }
        } ?? Variant.allCases
        let detail = CommandLine.arguments.contains("--detail")
        let ownerKnown = !CommandLine.arguments.contains("--no-owner")
        model.settings.audioRetention = .forever
        model.settings.learnOwnVoice = false
        applyTuning(model)
        var owners: [String: OwnerVoice] = [:]
        for entry in all { owners[entry.id] = await ownerVoice(entry, all: all, model: model) }
        say("owner known from dictations: \(owners.values.filter { $0.profile != nil }.count) of \(all.count) meetings")

        let missing = all.flatMap { entry in
            Set(Situation.all.flatMap(\.files)).flatMap { [wordsFile(entry, $0), cache(entry, $0 + ".heard")] }
                + Set(Situation.all.flatMap { [$0.call, $0.learnCall].compactMap { $0 } }).map { cache(entry, $0 + ".source") }
        }.filter { !FileManager.default.fileExists(atPath: $0.path) }
        guard missing.isEmpty else {
            say("\(missing.count) recordings were not heard yet. Run --voice-eval listen first.")
            return 1
        }
        for situation in Situation.all where chosen == nil || situation.name.contains(chosen!) {
            say("\n\(situation.name)")
            say("method             words wrong (spread)    people wrong  not me / missed me   known: right wrong none (asked)   strangers: wrong none (asked)  wrong name words  hidden")
            for variant in variants {
                var results: [Result] = []
                for fold in 0...1 {
                    results += await run(model, all, situation, variant, fold: fold, owners: ownerKnown ? owners : [:])
                }
                report(variant, results, meetings: all.count, detail: detail)
            }
        }
        return 0
    }

    private static func run(
        _ model: AppModel, _ all: [Entry], _ situation: Situation, _ variant: Variant, fold: Int,
        owners: [String: OwnerVoice]
    ) async -> [Result] {
        let store = model.store
        let meetings = model.meetings
        store.deleteAll()
        meetings.corrections = [:]
        meetings.method = variant == .today ? .source : .voices
        meetings.evidence = variant == .today ? .prints : VoiceDecider.Evidence(rawValue: variant.rawValue)!
        var running: Entry!
        meetings.savedSource = { _, blank in
            guard let file = situation.file(blank.track, first: isFirst(running, in: all)),
                let heard = load(HeardFile.self, cache(running, file + ".heard"))
            else { return nil }
            var source = blank
            source.voices = heard.track
            source.cadence = heard.cadence
            return source
        }
        meetings.savedSourceVoices = { _, _ in
            guard let file = situation.file(.system, first: isFirst(running, in: all)), let heard = load(HeardBySource.self, cache(running, file + ".source")) else { return nil }
            var voices = SourceSeparator.Voices()
            voices.spans = zip(heard.spans, heard.speakers).map { ($0[0], $0[1], $1) }
            voices.prints = heard.prints
            voices.seconds = heard.seconds
            return voices
        }

        var results: [Result] = []
        var met = Set<String>()
        var answered: [String: OwnerVoice] = [:]
        // First every session where people are met, then the ones where they should be recognized.
        for entry in all.filter({ isFirst($0, in: all) }) + all.filter({ !isFirst($0, in: all) }) {
            running = entry
            let id = UUID().uuidString
            // An answer given in an earlier meeting of the same group still counts.
            store.saveOwnerVoice(answered[entry.group + entry.owner] ?? owners[entry.id] ?? OwnerVoice())
            guard (try? store.beginMeeting(id: id, micFile: id + ".mic.sjournal", systemFile: id + ".call.sjournal")) != nil,
                let reference = try? words(entry)
            else { continue }
            for track in [MeetingSegment.Track.mic, .system] {
                guard let file = situation.file(track, first: isFirst(entry, in: all)), let chunks = load([HeardChunk].self, wordsFile(entry, file))
                else { continue }
                for (segment, times) in segments(chunks, meeting: id, track: track) {
                    store.addSegment(segment)
                    store.saveWords(times, for: segment)
                }
            }
            let before = store.segments(of: id).map(\.text).sorted()
            store.updateMeeting(id) {
                $0.duration = entry.seconds
                $0.status = .finishing
            }
            await meetings.finish(id)
            let wasAsked = store.meeting(id).map { !meetings.voicesToChoose($0).isEmpty } ?? false
            // The owner points out their voice, as they would on the screen.
            if wasAsked, CommandLine.arguments.contains("--answers"),
                let key = measure(store, id, entry, situation, reference, met: [], later: false).1[entry.owner]
            {
                meetings.mergeVoices(id, key, into: MeetingSegment.me)
                answered[entry.group + entry.owner] = store.ownerVoice
            }
            if before.reduce(0, { $0 + $1.wordCount }) != store.segments(of: id).reduce(0, { $0 + $1.text.wordCount }) {
                say("WORDS LOST in \(entry.id)")
            }

            var (result, speakers, _) = measure(store, id, entry, situation, reference, met: met, later: !isFirst(entry, in: all))
            result.asked = wasAsked
            // Strangers and known people swap between the two folds.
            let everyone = Set(all.filter { $0.group == entry.group }.flatMap(\.people)).sorted()
            let others = everyone.filter { $0 != entry.owner && entry.people.contains($0) }
            if isFirst(entry, in: all) {
                for person in others where everyone.firstIndex(of: person)! % 2 == fold {
                    // Met here, whether or not the method managed to learn the voice.
                    met.insert(person)
                    guard let key = speakers[person], key != MeetingSegment.me else { continue }
                    if variant == .today {
                        guard let print = store.meeting(id)?.details.voices?[key] else { continue }
                        meetings.learnBySource(person, print)
                    } else {
                        meetings.setSpeakerName(id, speaker: key, name: person)
                    }
                }
            }
            results.append(result)
        }
        return results
    }

    /// Scores a finished meeting. Also returns which speaker key holds most of each person's words.
    private static func measure(
        _ store: Store, _ id: String, _ entry: Entry, _ situation: Situation, _ reference: [SpokenWord],
        met: Set<String>, later: Bool
    ) -> (Result, [String: String], [String: String]) {
        let meeting = store.meeting(id)!
        let times = store.words(of: id)
        var result = Result(meeting: entry.id, group: entry.group)
        var said: [(text: String, middle: Double, speaker: String, track: MeetingSegment.Track, echo: Bool)] = []
        for segment in store.segments(of: id) {
            for (text, time) in zip(WordTime.split(segment.text), times[segment.id] ?? []) {
                let middle = segment.start + (time.start + time.end) / 2
                said.append((text, middle, segment.speaker, segment.track, segment.echo))
            }
        }
        // Each source on its own: a call word that is also on the microphone
        // was said once and heard twice, and showing it twice must count.
        var truth = [String?](repeating: nil, count: said.count)
        for track in [MeetingSegment.Track.mic, .system] {
            let places = said.indices.filter { said[$0].track == track }
            for (place, person) in zip(places, whoSaid(places.map { (said[$0].text, said[$0].middle) }, reference)) {
                truth[place] = person
            }
        }
        var counts: [String: [String: Int]] = [:]
        var total = 0
        var wrongName = 0
        for (word, person) in zip(said, truth) {
            guard let person, !word.echo else { continue }
            total += 1
            counts[word.speaker, default: [:]][person, default: 0] += 1
            let shown = word.speaker == MeetingSegment.me ? entry.owner : meeting.details.speakerNames[word.speaker]
            if let shown, shown != person { wrongName += 1 }
        }
        guard total > 0 else { return (result, [:], [:]) }
        // Whose voice a line is shown under: whoever says most of it.
        let holder = counts.compactMapValues { $0.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
        let unsure = Set(meeting.details.unsure ?? [])
        var place = 0
        for segment in store.segments(of: id) {
            let count = min(WordTime.split(segment.text).count, times[segment.id]?.count ?? 0)
            defer { place += count }
            guard !segment.echo else { continue }
            let real = truth[place..<place + count].compactMap { $0 }
            let wrong = real.filter { $0 != holder[segment.speaker] }.count
            result.marks.all += 1
            guard unsure.contains(segment.id) else {
                result.unmarked.words += real.count
                result.unmarked.wrong += wrong
                continue
            }
            result.marks.lines += 1
            result.marks.words += real.count
            result.marks.wrongWords += wrong
            if wrong * 2 > real.count { result.marks.wrong += 1 }
        }
        let people = Array(Set(truth.compactMap { $0 })).sorted()
        result.wrong = 1 - Double(bestAssignment(counts, people: people)) / Double(total)
        result.realPeople = entry.people.count
        result.heardPeople = Set(said.filter { !$0.echo }.map(\.speaker)).count
        result.wrongName = Double(wrongName) / Double(total)
        let me = counts[MeetingSegment.me] ?? [:]
        let shownMe = me.values.reduce(0, +)
        let mine = counts.values.reduce(0) { $0 + ($1[entry.owner] ?? 0) }
        result.notMine = shownMe == 0 ? 0 : 1 - Double(me[entry.owner] ?? 0) / Double(shownMe)
        result.missedMine = mine == 0 ? 0 : 1 - Double(me[entry.owner] ?? 0) / Double(mine)
        let here = Set([entry.owner] + (situation.shared ? [entry.beside] : []))
        let atMicrophone = zip(said, truth).filter { $0.0.track == .mic && here.contains($0.1 ?? "") }
        if situation.call != nil, !atMicrophone.isEmpty {
            result.hidden = Double(atMicrophone.filter(\.0.echo).count) / Double(atMicrophone.count)
        }

        var speakers: [String: String] = [:]
        // Where most of someone's words went, even when the voice is mostly someone else.
        var shownIn: [String: String] = [:]
        for person in entry.people {
            let rows = counts.map { ($0.key, $0.value[person] ?? 0) }.filter { $0.1 > 0 }
            // A voice belongs to a person when it holds most of their words and they are most of it.
            guard let best = rows.max(by: { ($0.1, $1.0) < ($1.1, $0.0) }) else { continue }
            shownIn[person] = best.0
            guard counts[best.0]!.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key == person
            else { continue }
            speakers[person] = best.0
        }
        guard later else { return (result, speakers, shownIn) }
        for person in entry.people where person != entry.owner {
            let key = shownIn[person]
            let shown = key.flatMap { $0 == MeetingSegment.me ? "me" : meeting.details.speakerNames[$0] }
            let asked = key.flatMap { meeting.details.suggestions?[$0]?.name }
            if met.contains(person) {
                if shown == person { result.known.right += 1 } else if shown != nil { result.known.wrong += 1 } else {
                    result.known.none += 1
                    if asked == person { result.known.asked += 1 }
                }
            } else {
                if shown != nil { result.strangers.wrong += 1 } else { result.strangers.none += 1 }
                if asked != nil { result.strangers.asked += 1 }
            }
        }
        return (result, speakers, shownIn)
    }

    private static func report(_ variant: Variant, _ results: [Result], meetings: Int, detail: Bool) {
        // Both folds separate voices the same way; words and people are counted once.
        let once = Array(results.prefix(results.count / 2))
        guard !once.isEmpty else { return }
        func mean(_ value: (Result) -> Double) -> Double { once.map(value).reduce(0, +) / Double(once.count) * 100 }
        let wrong = once.map(\.wrong).sorted()
        let miscounted = once.filter { $0.heardPeople != $0.realPeople }.count
        let off = Double(once.reduce(0) { $0 + abs($1.heardPeople - $1.realPeople) }) / Double(once.count)
        func sum(_ value: (Result) -> Int) -> Int { results.reduce(0) { $0 + value($1) } }
        func pad(_ text: String, _ width: Int) -> String { text.padding(toLength: max(width, text.count), withPad: " ", startingAt: 0) }
        say(
            pad(variant.title, 19)
                + pad(String(format: "%.1f%% (%.1f to %.1f)", mean(\.wrong), wrong.first! * 100, wrong.last! * 100), 24)
                + pad(String(format: "%d/%d, %.1f off", miscounted, once.count, off), 14)
                + pad(String(format: " %.1f%% / %.1f%%", mean(\.notMine), mean(\.missedMine)), 21)
                + pad("\(sum(\.known.right)) \(sum(\.known.wrong)) \(sum(\.known.none)) (\(sum(\.known.asked)))", 33)
                + pad("\(sum(\.strangers.wrong)) \(sum(\.strangers.none)) (\(sum(\.strangers.asked)))", 31)
                + pad(String(format: "%.1f%%", results.map(\.wrongName).reduce(0, +) / Double(results.count) * 100), 18)
                + pad(String(format: "%.1f%%", mean(\.hidden)), 8) + "asked \(once.filter(\.asked).count)")
        let marks = once.map(\.marks), rest = once.map(\.unmarked)
        func all(_ values: [Int]) -> Int { values.reduce(0, +) }
        func part(_ a: Int, _ b: Int) -> Double { Double(a) / Double(max(1, b)) * 100 }
        say(String(
            format: "    marked as uncertain: %d of %d lines (%.1f%%), %d in %d meetings; really somebody else: %.0f%% of them, %.0f%% of their words, against %.1f%% of the words without a mark",
            all(marks.map(\.lines)), all(marks.map(\.all)), part(all(marks.map(\.lines)), all(marks.map(\.all))), all(marks.map(\.lines)), once.filter { $0.marks.lines > 0 }.count,
            part(all(marks.map(\.wrong)), all(marks.map(\.lines))), part(all(marks.map(\.wrongWords)), all(marks.map(\.words))), part(all(rest.map(\.wrong)), all(rest.map(\.words)))))
        if detail {
            for result in once {
                say(String(
                    format: "    %@ wrong %.1f%%, people %d of %d, not me %.1f%%, missed me %.1f%%", result.meeting,
                    result.wrong * 100, result.heardPeople, result.realPeople, result.notMine * 100, result.missedMine * 100))
            }
        }
    }
}
