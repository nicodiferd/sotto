import Foundation

/// Decides who said what in a meeting, by voice.
///
/// Both sources are listened to the same way. Which source a voice came from
/// is one small hint among others: it can tip a close call, it never decides
/// alone once the owner's voice is known. Pure logic over numbers, so every
/// rule here can be tested without audio or models.
struct VoiceDecider {
    /// What takes part in deciding who a voice is.
    enum Evidence: String, CaseIterable { case prints, cadence, both }

    struct Tuning {
        /// A voice at least this alike (cosine of prints) is that person.
        var sure: Float = 0.68
        /// From here on it is worth asking.
        var maybe: Float = 0.5
        /// Below this, with enough speech, two voices are different people.
        var different: Float = 0.35
        /// The runner-up has to be this far behind.
        var lead: Float = 0.12
        /// Speech needed before a print can name anyone, in seconds.
        var enough = 6.0
        /// The same voice on the microphone and on the call.
        var sameAcross: Float = 0.62
        /// Two voices of one source that are really one.
        var sameWithin: Float = 0.68
        /// How much the microphone speaks for the owner, and an expected name for a person.
        var hint: Float = 0.06
        /// A voice with less clear speech than this is checked against the others first.
        /// In a long meeting; a short one asks for less, down to `leastSeconds`.
        var smallSeconds = 5.0
        var leastSeconds = 3.0
        /// Up to this much speech, a voice also has to sound like one person
        /// throughout. People talking over each other make short voices that do not.
        var briefSeconds = 15.0
        var steady: Float = 0.58
        /// A brief voice at least this much like someone who talks more, and
        /// clearly more than like anyone else, is a scrap of them.
        var scrap: Float = 0.45
        /// Beside one main voice on the microphone, less talk than this is
        /// background, not a second person to choose from.
        var asideShare = 0.05
        var asideSeconds = 10.0
        /// During a call: how surely each part of a line has to sound like a
        /// voice before the line shows it ahead of time.
        var hintAlike: Float = 0.6
        var hintLead: Float = 0.2
        /// False calls everyone at the microphone "me" until the owner's
        /// voice is known, as before. Only for comparing.
        var asksWhenShared = true
    }

    struct Person {
        var id: String
        var name: String
        var profile: VoiceProfile
    }

    struct Source {
        var track: MeetingSegment.Track
        var voices: VoiceTrack
        var segments: [MeetingSegment]
        /// Word times by segment id, in seconds from the start of the segment.
        var words: [String: [WordTime]]
        /// How each voice talks, when it was measured.
        var cadence: [Cadence?] = []

        /// Measures how each voice talks. Needs the audio, so it happens before deciding.
        mutating func measureCadence(_ samples: [Float]) {
            let credit = VoiceDecider().credit(self)
            var turns: [Int: [[Cadence.Word]]] = [:]
            var last: (voice: Int, end: Double)?
            for segment in segments.sorted(by: { $0.start < $1.start }) {
                let times = words[segment.id] ?? []
                for (index, text) in WordTime.split(segment.text).enumerated() {
                    guard let time = times[safe: index], let voice = credit[segment.id]?[safe: index] else { continue }
                    let word = Cadence.Word(text: text, start: segment.start + time.start, end: segment.start + time.end)
                    if let last, last.voice == voice, word.start - last.end < 2, turns[voice]?.isEmpty == false {
                        turns[voice]![turns[voice]!.count - 1].append(word)
                    } else {
                        turns[voice, default: []].append([word])
                    }
                    last = (voice, word.end)
                }
            }
            cadence = (0..<voices.count).map { voice in
                Cadence.measure(samples: samples, spans: voices.spans(voice, solo: true), turns: turns[voice] ?? [])
            }
        }
    }

    struct Outcome {
        /// Segments that hold more than one voice, cut where the voice changes.
        var splits: [String: [Store.SegmentPiece]] = [:]
        /// Who says each segment or piece, by its id, and whether it is an echo.
        var labels: [String: (speaker: String, echo: Bool)] = [:]
        var heard: [String: HeardVoice] = [:]
        /// People Sotto is sure of, by speaker key.
        var names: [String: String] = [:]
        var suggestions: [String: NameSuggestion] = [:]
        /// The owner was found by voice.
        var meByVoice = false
        /// Several people share the microphone and the owner's voice is not
        /// known: the voices they can choose theirs from.
        var askMe: [String] = []
        /// Lines whose voice was too short to judge.
        var unsure: Set<String> = []
        /// The one of them that sounds most like the few dictations so far.
        var likelyMe: String?
    }

    var tuning = Tuning()
    var evidence = Evidence.prints
    var owner: VoiceProfile?
    /// The user said nobody at the microphone is them.
    var noneIsMe = false
    /// What few dictations there are, while they are too few to know the owner.
    var ownerHint: VoiceProfile?
    var people: [Person] = []
    /// Names typed for this meeting, from the calendar, or from earlier
    /// meetings with the same title. A hint, never proof and never a limit.
    var expected: Set<String> = []
    /// Names typed for this meeting only.
    var typed: [String] = []
    /// Where each voice talked that the user named during the call.
    var named: [[Meeting.Spot]] = []

    // MARK: Deciding

    /// One voice of one source while it is being placed.
    private struct Heard {
        let source: Int
        let voice: Int
        var print: [Float]?
        var seconds: Double
        var words: Int
        var firstWord: Double
        var cadence: Cadence?
        /// The user named this voice during the call.
        var isNamed: Bool
    }

    func decide(_ sources: [Source], meetingID: String, at date: Date = Date()) -> Outcome {
        var outcome = Outcome()

        // 1. Who says each word, per source.
        var credits: [[String: [Int]]] = []
        /// Which of those words come from a voice too short to judge.
        var doubts: [[String: [Bool]]] = []
        var voices: [Heard] = []
        for (number, source) in sources.enumerated() {
            var credit = credit(source)
            let named = namedVoices(source, credit)
            let (folded, unsure) = foldSmallVoices(source, credit, keeping: named)
            doubts.append(credit.mapValues { $0.map(unsure.contains) })
            for (id, list) in credit { credit[id] = list.map { folded[$0] ?? $0 } }
            credits.append(credit)
            var count: [Int: Int] = [:]
            var first: [Int: Double] = [:]
            for segment in source.segments {
                for (index, voice) in (credit[segment.id] ?? []).enumerated() {
                    count[voice, default: 0] += 1
                    let start = segment.start + (source.words[segment.id]?[safe: index]?.start ?? 0)
                    first[voice] = min(first[voice] ?? .infinity, start)
                }
            }
            for (voice, words) in count.sorted(by: { $0.key < $1.key }) {
                let prints = voice < source.voices.prints.count ? source.voices.prints[voice] : []
                voices.append(
                    Heard(
                        source: number, voice: voice, print: VoiceTrack.center(prints),
                        seconds: prints.reduce(0) { $0 + $1.seconds }, words: words, firstWord: first[voice] ?? 0,
                        cadence: source.cadence[safe: voice] ?? nil, isNamed: named.contains(voice)))
            }
        }

        // 2. One person heard on both sources is one person.
        var group = Array(voices.indices)
        for (a, b) in linked(voices, sources) {
            let (from, to) = (group[b], group[a])
            for index in group.indices where group[index] == from { group[index] = to }
        }
        let members = Dictionary(grouping: voices.indices) { group[$0] }

        // 3. The owner.
        let me = findOwner(voices, members, sources)
        let choices = me.asks ? members.keys.filter { isMicrophone(members[$0]!, voices, sources) } : []
        outcome.meByVoice = me.byVoice && !me.groups.isEmpty

        // 4. Keys: "me", then "them" for a single other person, or s1, s2... as they are first heard.
        let first = { (g: Int) in members[g]!.map { voices[$0].firstWord }.min() ?? 0 }
        let others = members.keys.filter { !me.groups.contains($0) }.sorted { (first($0), $0) < (first($1), $1) }
        var keys: [Int: String] = [:]
        for g in me.groups { keys[g] = MeetingSegment.me }
        for (index, g) in others.enumerated() {
            keys[g] = others.count == 1 && !contradictsTypedName(members[g]!.map { voices[$0] })
                ? MeetingSegment.them : "s\(index + 1)"
        }

        outcome.askMe = choices.sorted { first($0) < first($1) }.compactMap { keys[$0] }

        // 5. Cut and label the transcript.
        let owning = me.byVoice
        for (number, source) in sources.enumerated() {
            for segment in source.segments {
                let list = credits[number][segment.id] ?? []
                let doubt = doubts[number][segment.id] ?? []
                // A doubtful stretch is cut out too, so that the rest of the line is not in doubt.
                let speakers = list.enumerated().map { index, voice in
                    let place = voices.firstIndex { $0.source == number && $0.voice == voice }!
                    return keys[group[place]]! + (doubt[index] ? MeetingSegment.maybe : "")
                }
                let pieces = Self.cut(segment, words: source.words[segment.id] ?? [], speakers: speakers).map { piece in
                    guard piece.segment.speaker.hasSuffix(MeetingSegment.maybe) else { return piece }
                    var piece = piece
                    piece.segment.speaker.removeLast(MeetingSegment.maybe.count)
                    outcome.unsure.insert(piece.segment.id)
                    return piece
                }
                if pieces.count > 1 { outcome.splits[segment.id] = pieces }
                for piece in pieces {
                    outcome.labels[piece.segment.id] = (piece.segment.speaker, segment.echo)
                }
            }
        }
        markEchoes(&outcome, sources: sources, voices: voices, group: group, keys: keys, ownerKnown: owning)

        // 6. What each voice sounds like, and who that is.
        for (g, key) in keys {
            let samples = (members[g] ?? []).compactMap { index -> VoiceSample? in
                let voice = voices[index]
                guard let print = voice.print, voice.seconds >= 1 else { return nil }
                return VoiceSample(
                    print: print, seconds: voice.seconds,
                    source: sources[voice.source].track == .mic ? .microphone : .call, heardAt: date,
                    meetingID: meetingID, speaker: key, cadence: voice.cadence)
            }
            guard !samples.isEmpty else { continue }
            outcome.heard[key, default: HeardVoice()].samples += samples
        }
        let open = outcome.heard.filter { $0.key != MeetingSegment.me }.mapValues(\.samples)
        let match = match(open)
        outcome.names = match.sure.mapValues(\.name)
        outcome.suggestions = match.maybe.mapValues { NameSuggestion(name: $0.name, reason: .voice) }
        // Too few dictations to be sure of the owner can still be a hint.
        if !outcome.askMe.isEmpty, let hint = ownerHint {
            let likely = outcome.askMe.compactMap { key in
                outcome.heard[key].flatMap { Self.printScore($0.samples, hint) }.map { (key, $0) }
            }.sorted { $0.1 > $1.1 }
            if let best = likely.first, best.1 >= tuning.maybe, best.1 - (likely.dropFirst().first?.1 ?? -1) >= tuning.lead {
                outcome.likelyMe = best.0
            }
        }
        return outcome
    }

    /// Someone at the microphone, not the call heard through it. An echo has
    /// about as many words on the call; a person here has a scrap at most.
    private func isMicrophone(_ members: [Int], _ voices: [Heard], _ sources: [Source]) -> Bool {
        let words = members.reduce(into: [MeetingSegment.Track: Int]()) { $0[sources[voices[$1].source].track, default: 0] += voices[$1].words }
        return (words[.mic] ?? 0) > 2 * (words[.system] ?? 0)
    }

    /// A single other voice is shown under the one name typed for the
    /// meeting, unless Sotto knows that person and this is not them.
    private func contradictsTypedName(_ heard: [Heard]) -> Bool {
        guard typed.count == 1, let person = people.first(where: { VocabularyText.key($0.name) == VocabularyText.key(typed[0]) })
        else { return false }
        let samples = heard.compactMap { voice in
            voice.print.map { VoiceSample(print: $0, seconds: voice.seconds, source: .call) }
        }
        guard samples.reduce(0, { $0 + $1.seconds }) >= tuning.enough,
            let score = Self.printScore(samples, person.profile)
        else { return false }
        return score < tuning.different
    }

    fileprivate func credit(_ source: Source) -> [String: [Int]] {
        var result: [String: [Int]] = [:]
        // Credited in one run, so a voice carries over from one stretch to the next.
        let ordered = source.segments.sorted { $0.start < $1.start }
        var times: [WordTime] = []
        for segment in ordered {
            let words = WordTime.split(segment.text)
            let known = source.words[segment.id] ?? []
            let used = known.count == words.count
                ? known : WordTime.align(segment.text, to: [], length: segment.end - segment.start)
            times += used.map { WordTime(start: segment.start + $0.start, end: segment.start + $0.end) }
        }
        let voices = WordCredit.voices(for: times, in: source.voices)
        var offset = 0
        for segment in ordered {
            let count = WordTime.split(segment.text).count
            result[segment.id] = voices[offset..<offset + count].map { $0 ?? 0 }
            offset += count
        }
        return result
    }

    /// Someone who says little is still someone. A scrap of sound is not: a
    /// voice with next to no clear speech joins the voice it sounds like most,
    /// or the one talking around it when there is nothing to compare.
    /// Someone the user named is not a scrap, however little they said.
    private func foldSmallVoices(_ source: Source, _ credit: [String: [Int]], keeping kept: Set<Int>) -> (folded: [Int: Int], unsure: Set<Int>) {
        var words: [Int: Int] = [:]
        for list in credit.values { for voice in list { words[voice, default: 0] += 1 } }
        let prints = source.voices.prints
        func seconds(_ voice: Int) -> Double {
            voice < prints.count ? prints[voice].reduce(0) { $0 + $1.seconds } : 0
        }
        let total = words.keys.reduce(0) { $0 + seconds($1) }
        let limit = max(tuning.leastSeconds, min(tuning.smallSeconds, total * 0.02))
        var folded: [Int: Int] = [:]
        // Only joined because there was too little to tell.
        var unsure = Set<Int>()
        let bySize = words.keys.sorted { (words[$0]!, $1) < (words[$1]!, $0) }
        for voice in bySize where !kept.contains(voice) && words.count - folded.count > 1 {
            let others = words.keys.filter { $0 != voice && folded[$0] == nil }
            let mine = voice < prints.count ? VoiceTrack.center(prints[voice]) : nil
            let scored = others.map { other -> (Int, Float) in
                guard let mine, other < prints.count, let theirs = VoiceTrack.center(prints[other]) else { return (other, -1) }
                return (other, VoicePrints.similarity(mine, theirs))
            }
            guard let best = scored.max(by: { ($0.1, words[$0.0]!) < ($1.1, words[$1.0]!) }) else { continue }
            let small = seconds(voice) < limit
                || (seconds(voice) < tuning.briefSeconds && VoiceTrack.steadiness(prints[voice]) < tuning.steady)
            if best.1 >= (small ? -1 : tuning.sameWithin) { folded[voice] = best.0 }
            if small, best.1 < tuning.sameWithin { unsure.insert(voice) }
        }
        // Follow chains to the voice that stayed.
        var final = folded
        for voice in folded.keys {
            var target = folded[voice]!
            var isUnsure = unsure.contains(voice)
            while let next = folded[target] {
                isUnsure = isUnsure || unsure.contains(target)
                target = next
            }
            final[voice] = target
            if isUnsure { unsure.insert(voice) }
        }
        return (final, unsure)
    }

    /// The voice behind each name the user gave during the call: the one that
    /// says most of what was said under it, unless it mostly says other things.
    private func namedVoices(_ source: Source, _ credit: [String: [Int]]) -> Set<Int> {
        guard !named.isEmpty else { return [] }
        var said = [[Int: Int]](repeating: [:], count: named.count)
        var all: [Int: Int] = [:]
        for segment in source.segments {
            let list = credit[segment.id] ?? []
            let known = source.words[segment.id] ?? []
            let times = known.count == list.count ? known : WordTime.align(segment.text, to: [], length: segment.end - segment.start)
            for (voice, time) in zip(list, times) {
                all[voice, default: 0] += 1
                let middle = segment.start + (time.start + time.end) / 2
                for (index, spots) in named.enumerated()
                where spots.contains(where: { $0.track == source.track.rawValue && $0.start <= middle && middle <= $0.end }) {
                    said[index][voice, default: 0] += 1
                }
            }
        }
        return Set(said.compactMap { counts in
            counts.max { ($0.value, $1.key) < ($1.value, $0.key) }.flatMap { $0.value * 2 > all[$0.key, default: 0] ? $0.key : nil }
        })
    }

    /// Voices of the microphone and the call that are the same person, closest first.
    private func linked(_ voices: [Heard], _ sources: [Source]) -> [(Int, Int)] {
        var pairs: [(Int, Int, Float)] = []
        for a in voices.indices where sources[voices[a].source].track == .mic {
            for b in voices.indices where sources[voices[b].source].track == .system {
                guard let one = voices[a].print, let two = voices[b].print else { continue }
                let score = VoicePrints.similarity(one, two)
                // Talking at the same moments on both sources is what an echo does.
                let together = overlap(sources[voices[a].source], voices[a].voice, sources[voices[b].source], voices[b].voice)
                if score >= tuning.sameAcross - (together > 0.6 ? 0.15 : 0) { pairs.append((a, b, score)) }
            }
        }
        var used = Set<Int>()
        var links = pairs.sorted { $0.2 > $1.2 }.compactMap { a, b, _ -> (Int, Int)? in
            guard !used.contains(a), !used.contains(b) else { return nil }
            used.formUnion([a, b])
            return (a, b)
        }
        // Scraps: a few seconds of someone who is heard better elsewhere.
        for scrap in voices.indices where !used.contains(scrap) && !voices[scrap].isNamed && voices[scrap].seconds < tuning.briefSeconds {
            guard let print = voices[scrap].print else { continue }
            let near = voices.indices.compactMap { other -> (Int, Float)? in
                guard voices[other].seconds >= tuning.briefSeconds,
                    let theirs = voices[other].print
                else { return nil }
                return (other, VoicePrints.similarity(print, theirs))
            }.sorted { $0.1 > $1.1 }
            if let best = near.first, best.1 >= tuning.scrap, best.1 - (near.dropFirst().first?.1 ?? 0) >= tuning.lead {
                links.append((best.0, scrap))
            }
        }
        return links
    }

    /// Share of the first voice's talk during which the second is talking too, give or take an echo's delay.
    private func overlap(_ a: Source, _ first: Int, _ b: Source, _ second: Int) -> Double {
        guard first < a.voices.count, second < b.voices.count else { return 0 }
        let mine = a.voices.activity[first]
        let theirs = b.voices.activity[second]
        let late = 5
        var talking = 0
        var both = 0
        for index in mine.indices where mine[index] >= 128 {
            talking += 1
            if (max(0, index - 2 * late)...index).contains(where: { $0 < theirs.count && theirs[$0] >= 128 }) { both += 1 }
        }
        return talking == 0 ? 0 : Double(both) / Double(talking)
    }

    // MARK: The owner

    private func findOwner(
        _ voices: [Heard], _ members: [Int: [Int]], _ sources: [Source]
    ) -> (groups: Set<Int>, byVoice: Bool, asks: Bool) {
        func onMicrophone(_ g: Int) -> Bool { members[g]!.contains { sources[voices[$0].source].track == .mic } }
        let microphone = Set(members.keys.filter(onMicrophone))
        if noneIsMe { return ([], false, false) }
        // Without the owner's voice, the microphone is all there is to go by.
        // A voice that is mostly on the call is the call coming out of the speakers.
        guard let owner, !owner.isEmpty else {
            let own = microphone.filter { isMicrophone(members[$0]!, voices, sources) }
            let words = own.reduce(into: [Int: Int]()) { $0[$1] = members[$1]!.reduce(0) { $0 + voices[$1].words } }
            let total = Double(max(1, words.values.reduce(0, +)))
            // One person at the microphone is the owner; several are a question for them.
            let people = own.filter { g in
                Double(words[g]!) / total >= tuning.asideShare
                    || members[g]!.reduce(0, { $0 + voices[$1].seconds }) >= tuning.asideSeconds
            }
            guard tuning.asksWhenShared else { return (own, false, false) }
            return people.count > 1 ? ([], false, true) : (people.isEmpty ? own : people, false, false)
        }
        let scored = members.keys.map { g -> (Int, Float, Double) in
            let own = members[g]!.compactMap { index -> VoiceSample? in
                guard let print = voices[index].print else { return nil }
                return VoiceSample(
                    print: print, seconds: voices[index].seconds, source: .microphone, cadence: voices[index].cadence)
            }
            let score = self.score(own, against: owner) ?? -1
            return (g, score + (onMicrophone(g) ? tuning.hint : -tuning.hint), own.reduce(0) { $0 + $1.seconds })
        }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }
        guard let best = scored.first else { return ([], false, false) }
        // Less than sure is enough only for the best of several voices, on the
        // microphone, and well ahead of the others.
        let runnerUp = scored.dropFirst().first?.1
        if best.2 >= tuning.leastSeconds,
            best.1 >= tuning.sure
                || (best.1 >= tuning.maybe && onMicrophone(best.0) && best.1 - (runnerUp ?? best.1) >= tuning.lead)
        {
            return ([best.0], true, false)
        }
        // Nobody sounds like the owner. A lone voice with too little speech to
        // tell is still theirs; one that clearly sounds different is not.
        if microphone.count == 1, let only = microphone.first, let entry = scored.first(where: { $0.0 == only }),
            entry.2 < tuning.enough || entry.1 >= tuning.different
        {
            return ([only], false, false)
        }
        return ([], true, false)
    }

    // MARK: Matching people

    /// How alike a voice and a profile are, from -1 to 1. Nil when they cannot be compared.
    func score(_ voice: [VoiceSample], against profile: VoiceProfile) -> Float? {
        let sound = Self.printScore(voice, profile)
        switch evidence {
        case .prints: return sound
        case .cadence: return CadenceMatch.score(voice, profile)
        case .both:
            guard let sound else { return nil }
            return sound + CadenceMatch.weight * ((CadenceMatch.score(voice, profile) ?? CadenceMatch.neutral) - CadenceMatch.neutral)
        }
    }

    /// The best comparison any hearing of the voice allows. Within a profile
    /// the closest hearings count, so knowing someone from a headset does not
    /// hurt recognizing them in a room.
    static func printScore(_ voice: [VoiceSample], _ profile: VoiceProfile) -> Float? {
        var best: Float?
        for sample in voice {
            let print = sample.print
            let scores = profile.samples.filter { $0.model == sample.model }.map { known in
                // Little speech makes a print less certain, on either side.
                VoicePrints.similarity(print, known.print) - (known.seconds < 6 ? 0.03 : 0)
            }.sorted(by: >)
            guard !scores.isEmpty else { continue }
            let top = scores.prefix(3)
            let value = top.reduce(0, +) / Float(top.count) * 0.5 + scores[0] * 0.5
            best = max(best ?? -1, value)
        }
        return best
    }

    struct Match {
        var sure: [String: Person] = [:]
        var maybe: [String: Person] = [:]
    }

    /// Which known person each voice is. A person is one voice at most, and a
    /// voice close to two people is a question, not an answer.
    func match(_ voices: [String: [VoiceSample]]) -> Match {
        var pairs: [(key: String, person: Person, score: Float, sure: Bool)] = []
        for (key, samples) in voices {
            let seconds = samples.reduce(0) { $0 + $1.seconds }
            let ranked = people.compactMap { person -> (Person, Float)? in
                guard let score = score(samples, against: person.profile) else { return nil }
                let hinted = expected.contains(VocabularyText.key(person.name))
                return (person, score + (hinted ? tuning.hint / 2 : 0))
            }.sorted { ($0.1, $1.0.id) > ($1.1, $0.0.id) }
            guard let best = ranked.first, best.1 >= tuning.maybe else { continue }
            // Sounding like the owner is a reason to doubt any other name.
            let rival = max(ranked.dropFirst().first?.1 ?? -1, owner.flatMap { score(samples, against: $0) } ?? -1)
            let clear = best.1 - rival >= tuning.lead
            pairs.append((key, best.0, best.1, best.1 >= tuning.sure && clear && seconds >= tuning.enough))
        }
        var match = Match()
        var taken = Set<String>()
        for pair in pairs.sorted(by: { ($0.sure ? 1 : 0, $0.score, $1.key) > ($1.sure ? 1 : 0, $1.score, $0.key) })
        where taken.insert(pair.person.id).inserted {
            if pair.sure { match.sure[pair.key] = pair.person } else { match.maybe[pair.key] = pair.person }
        }
        return match
    }

    // MARK: Cutting

    /// Cuts a segment where the speaker changes. Every word stays, in order.
    /// The first piece keeps the segment's id and the outer edges its times.
    static func cut(_ segment: MeetingSegment, words times: [WordTime], speakers: [String]) -> [Store.SegmentPiece] {
        let words = WordTime.split(segment.text)
        guard let first = speakers.first, words.count == speakers.count else {
            var same = segment
            same.speaker = speakers.first ?? segment.speaker
            return [Store.SegmentPiece(segment: same, words: times)]
        }
        guard Set(speakers).count > 1, times.count == words.count else {
            var same = segment
            same.speaker = Dictionary(grouping: speakers, by: { $0 }).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key ?? first
            return [Store.SegmentPiece(segment: same, words: times)]
        }
        var pieces: [Store.SegmentPiece] = []
        var from = 0
        for index in 1...words.count where index == words.count || speakers[index] != speakers[from] {
            var piece = segment
            if from > 0 { piece = MeetingSegment(
                id: UUID().uuidString, meetingID: segment.meetingID, track: segment.track, speaker: speakers[from],
                start: 0, end: 0, text: "", echo: segment.echo) }
            piece.speaker = speakers[from]
            piece.start = from == 0 ? segment.start : segment.start + times[from].start
            piece.end = index == words.count ? segment.end : segment.start + max(times[index - 1].end, times[from].start)
            piece.text = words[from..<index].joined(separator: " ")
            let shift = piece.start - segment.start
            pieces.append(
                Store.SegmentPiece(
                    segment: piece,
                    words: times[from..<index].map { WordTime(start: max(0, $0.start - shift), end: max(0, $0.end - shift)) }))
            from = index
        }
        return pieces
    }

    // MARK: Echoes

    /// The call coming out of the speakers and back in through the
    /// microphone. With voices known it is simple: someone from the call,
    /// on the microphone, while they are talking on the call.
    private func markEchoes(
        _ outcome: inout Outcome, sources: [Source], voices: [Heard], group: [Int], keys: [Int: String], ownerKnown: Bool
    ) {
        guard let mic = sources.firstIndex(where: { $0.track == .mic }),
            let call = sources.firstIndex(where: { $0.track == .system })
        else { return }
        func pieces(_ number: Int) -> [MeetingSegment] {
            sources[number].segments.flatMap { segment -> [MeetingSegment] in
                if let cut = outcome.splits[segment.id] { return cut.map(\.segment) }
                var whole = segment
                whole.speaker = outcome.labels[segment.id]?.speaker ?? segment.speaker
                return [whole]
            }
        }
        let callPieces = pieces(call)
        let callSpeakers = Set(callPieces.map(\.speaker))
        let sameWords = EchoDetector.echoes(in: pieces(mic) + callPieces)
        for piece in pieces(mic) {
            let onCall = callSpeakers.contains(piece.speaker) && piece.speaker != MeetingSegment.me
            let near = callPieces.contains {
                $0.speaker == piece.speaker && $0.start < piece.end + 0.6 && $0.end > piece.start - 0.6
            }
            // The owner saying the same words back is not an echo when the voice is theirs.
            let words = sameWords.contains(piece.id) && !(ownerKnown && piece.speaker == MeetingSegment.me)
            outcome.labels[piece.id]?.echo = (onCall && near) || words
        }
    }
}

/// Comparing how people talk. See `Cadence`.
enum CadenceMatch {
    /// How much each measure varies for one person, and between people, on
    /// the AMI development meetings.
    static let within: [Float] = [0.323, 0.197, 0.164, 0.675, 0.216, 0.178, 1.129, 0.232, 0.339]
    static let between: [Float] = [0.455, 0.194, 0.218, 4.011, 0.222, 0.154, 0.315, 0.260, 0.270]
    static let neutral: Float = 0.5
    static let weight: Float = 0.1

    /// 0 to 1, above a half when the two are more alike than two strangers.
    static func score(_ voice: [VoiceSample], _ profile: VoiceProfile) -> Float? {
        guard let mine = Cadence.average(voice.compactMap(\.cadence)), mine.seconds >= Cadence.enough,
            let theirs = Cadence.average(profile.samples.compactMap(\.cadence)), theirs.seconds >= Cadence.enough
        else { return nil }
        var evidence: Float = 0
        for (index, pair) in zip(mine.features, theirs.features).enumerated() {
            let difference = pair.0 - pair.1
            let same = 2 * within[index] * within[index]
            let other = same + 2 * between[index] * between[index]
            evidence += 0.5 * (log(other / same) + difference * difference * (1 / other - 1 / same))
        }
        return 1 / (1 + exp(-evidence))
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
