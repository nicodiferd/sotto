import Foundation

/// Puts names to voices while a meeting is still going. Pure state over
/// numbers: what has been heard goes in, what the screen shows comes out.
///
/// It is slower to name than the pass after the call and holds on to a name
/// once shown, because a name that jumps around is worse than one that comes
/// late. Nothing here is saved; the pass after the call has the final say.
struct LiveNamer {
    /// One voice of one recording, the same for the whole meeting.
    struct Voice: Hashable, Codable {
        var track: Int
        var channel: Int
        fileprivate var key: String { "\(track).\(channel)" }

        init(_ track: MeetingSegment.Track, _ channel: Int) {
            self.track = track.rawValue
            self.channel = channel
        }
        fileprivate init?(key: String) {
            let parts = key.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            (track, channel) = (parts[0], parts[1])
        }
    }

    /// What the user said about a voice during the call.
    enum Answer: Hashable {
        case name(String)
        case me
    }

    /// What is known outside the recording.
    struct Knowledge {
        var decider = VoiceDecider()
        /// The one name typed for the meeting, when there is one.
        var onlyTyped: String?
        var answers: [Voice: Answer] = [:]
        /// "None of these is me."
        var noneIsMe = false
    }

    /// Everything the live screen shows.
    struct View: Equatable {
        /// The transcript so far, cut where the speaker changes.
        var segments: [MeetingSegment] = []
        /// Names by speaker key; "me" needs none.
        var names: [String: String] = [:]
        /// Names the user gave.
        var given: Set<String> = []
        var suggestions: [String: String] = [:]
        /// Voices the user can pick theirs from.
        var askMe: [String] = []
        var voices: [String: [Voice]] = [:]
        /// The very voice each line was put down to, by line.
        var lineVoices: [String: Voice] = [:]
        /// Seconds of recording not listened to yet.
        var behind = 0.0

        /// A recent line of a voice, long enough to tell who it is.
        func sample(of speaker: String) -> MeetingSegment? {
            let lines = segments.filter { $0.speaker == speaker }
            return lines.last { $0.text.wordCount >= 6 } ?? lines.max { $0.text.count < $1.text.count }
        }

        /// The name a line shows, nil while its voice has none.
        func shown(_ speaker: String) -> String? { speaker == MeetingSegment.me ? "Me" : names[speaker] }
    }

    /// The speaker of a line nobody has been matched to yet.
    static let pending = "pending"

    private struct Piece {
        var segment: MeetingSegment
        var voice: Voice?
    }

    /// The transcript in pieces, by the id of the segment they came from.
    private var pieces: [String: [Piece]] = [:]
    private var order: [String] = []
    /// Segments whose voices are settled word by word.
    private var credited = Set<String>()
    private var numbers: [Voice: Int] = [:]
    private var words: [Voice: Int] = [:]
    private var centers: [Voice: (print: [Float], seconds: Double)] = [:]
    private var heardPrints: [Voice: Int] = [:]
    /// Frames a microphone voice talked, and how many of them each call voice
    /// talked too: an echo does so nearly all the time.
    private var talked = [Int](repeating: 0, count: LiveEar.voices)
    private var together = [[Int]](repeating: [Int](repeating: 0, count: LiveEar.voices), count: LiveEar.voices)
    private var compared = 0
    /// Voices found to be one person.
    private var same: [Voice: Voice] = [:]
    /// Who each voice was shown as, to hold on to it.
    private var me: Voice?
    private var named: [Voice: String] = [:]
    private var likelyEchoes = Set<String>()

    // MARK: Lines

    /// Takes in lines of the transcript that are new, or changed to an echo.
    mutating func add(_ segments: [MeetingSegment]) {
        for segment in segments {
            if pieces[segment.id] == nil {
                order.append(segment.id)
                pieces[segment.id] = [Piece(segment: segment, voice: nil)]
            }
            if segment.echo { likelyEchoes.insert(segment.id) }
        }
    }

    /// A first idea of who said a line, from the line itself, before its
    /// voices are known word by word.
    /// Every part of the line has to sound like the same voice.
    mutating func hint(_ segment: String, sounds parts: [[Float]], tuning: VoiceDecider.Tuning) {
        guard !parts.isEmpty, !credited.contains(segment), let first = pieces[segment]?.first, first.voice == nil else { return }
        var found: Voice?
        for print in parts {
            let ranked = centers.filter { $0.key.track == first.segment.track.rawValue && $0.value.seconds >= tuning.leastSeconds }
                .map { ($0.key, VoicePrints.similarity($0.value.print, print)) }.sorted { $0.1 > $1.1 }
            guard let best = ranked.first, best.1 >= tuning.hintAlike,
                best.1 - (ranked.dropFirst().first?.1 ?? 0) >= tuning.hintLead, found == nil || found == best.0
            else { return }
            found = best.0
        }
        pieces[segment] = [Piece(segment: first.segment, voice: found)]
    }

    func isSettled(_ segment: String) -> Bool { credited.contains(segment) }

    // MARK: Listening

    /// Takes in what was heard since last time.
    mutating func hear(_ all: [LiveEar.Heard], words times: [String: [WordTime]]) {
        compare(all)
        for heard in all {
            for channel in heard.voices.prints.indices {
                let prints = heard.voices.prints[channel]
                guard heardPrints.updateValue(prints.count, forKey: Voice(heard.track, channel)) != prints.count else { continue }
                guard let center = VoiceTrack.center(prints) else { continue }
                centers[Voice(heard.track, channel)] = (center, prints.reduce(0) { $0 + $1.seconds })
            }
            for id in order where !credited.contains(id) {
                guard let whole = pieces[id]?.first?.segment, whole.track == heard.track, whole.end <= heard.known else { continue }
                credit(id, whole, in: heard, times: times[id] ?? [])
            }
        }
    }

    private mutating func compare(_ all: [LiveEar.Heard]) {
        guard let mic = all.first(where: { $0.track == .mic })?.voices.activity,
            let call = all.first(where: { $0.track == .system })?.voices.activity
        else { return }
        let end = min(mic[0].count, call[0].count)
        // An echo comes up to a fifth of a second after the call.
        let late = 10
        guard end > compared else { return }
        var recent = [Int](repeating: -late - 1, count: LiveEar.voices)
        for voice in 0..<LiveEar.voices {
            for frame in max(0, compared - late)..<compared where call[voice][frame] >= 128 { recent[voice] = frame }
        }
        for frame in compared..<end {
            for voice in 0..<LiveEar.voices where call[voice][frame] >= 128 { recent[voice] = frame }
            for voice in 0..<LiveEar.voices where mic[voice][frame] >= 128 {
                talked[voice] += 1
                for other in 0..<LiveEar.voices where frame - recent[other] <= late { together[voice][other] += 1 }
            }
        }
        compared = end
    }

    private mutating func credit(_ id: String, _ whole: MeetingSegment, in heard: LiveEar.Heard, times: [WordTime]) {
        credited.insert(id)
        let count = WordTime.split(whole.text).count
        let known = times.count == count
            ? times : WordTime.align(whole.text, to: [], length: whole.end - whole.start)
        let voices = WordCredit.voices(
            for: known.map { WordTime(start: whole.start + $0.start, end: whole.start + $0.end) }, in: heard.voices)
        // Nobody was heard here: the hint, if any, is all there is.
        guard voices.contains(where: { $0 != nil }) else { return }
        let keys = voices.map { $0.map { Voice(heard.track, $0).key } ?? Self.pending }
        pieces[id] = VoiceDecider.cut(whole, words: known, speakers: keys).map {
            Piece(segment: $0.segment, voice: Voice(key: $0.segment.speaker))
        }
        for voice in voices.compactMap({ $0 }) { words[Voice(heard.track, voice), default: 0] += 1 }
    }

    // MARK: Who is who

    private func person(_ voice: Voice) -> Voice { same[voice] ?? voice }

    /// Finds voices that are one person, closest pairs first. Worked out anew
    /// each time, so an early mistake does not stay; what was together before
    /// gets the benefit of the doubt.
    private mutating func join(_ knowledge: Knowledge) {
        let tuning = knowledge.decider.tuning
        let ready = centers.filter { $0.value.seconds >= tuning.enough }.keys.sorted { ($0.track, $0.channel) < ($1.track, $1.channel) }
        var scores: [Voice: [Voice: Float]] = [:]
        var pairs: [(Voice, Voice, Float)] = []
        for (index, a) in ready.enumerated() {
            for b in ready[(index + 1)...] {
                let score = VoicePrints.similarity(centers[a]!.print, centers[b]!.print)
                scores[a, default: [:]][b] = score
                scores[b, default: [:]][a] = score
                var limit = a.track == b.track ? tuning.sameWithin : tuning.sameAcross
                if a.track < b.track, Double(together[a.channel][b.channel]) > 0.6 * Double(max(1, talked[a.channel])) { limit -= 0.15 }
                if same[a] != nil, same[a] == same[b] { limit -= 0.05 }
                if score >= limit { pairs.append((a, b, score)) }
            }
        }
        var groups: [Voice: Set<Voice>] = [:]
        for (a, b, _) in pairs.sorted(by: { $0.2 > $1.2 }) {
            let (one, two) = (groups[a] ?? [a], groups[b] ?? [b])
            guard !one.contains(b) else { continue }
            // Two voices of one recording that differ are two people, whatever both resemble elsewhere.
            let clash = one.contains { x in two.contains { y in x.track == y.track && (scores[x]?[y] ?? 1) < tuning.sameWithin } }
            // Two answers from the user keep two voices apart.
            guard !clash, Set(one.union(two).compactMap { knowledge.answers[$0] }).count < 2 else { continue }
            let all = one.union(two)
            for voice in all { groups[voice] = all }
        }
        same = groups.mapValues { all in
            all.min { (numbers[$0] ?? .max, $0.track, $0.channel) < (numbers[$1] ?? .max, $1.track, $1.channel) }!
        }
    }

    /// The view for what has been heard so far.
    mutating func view(_ knowledge: Knowledge, behind: Double = 0) -> View {
        join(knowledge)
        for id in order {
            for voice in (pieces[id] ?? []).compactMap(\.voice) where numbers[voice] == nil {
                // Every voice keeps a number of its own, in case it turns out to be somebody else.
                numbers[voice] = (numbers.values.max() ?? 0) + 1
            }
        }
        for (voice, first) in same where numbers[first] == nil { numbers[first] = numbers[voice] }
        let decider = knowledge.decider
        let tuning = decider.tuning
        let members = Dictionary(grouping: Set(numbers.keys).union(centers.keys)) { person($0) }
        func total(_ group: Voice, _ track: MeetingSegment.Track) -> Int {
            (members[group] ?? []).filter { $0.track == track.rawValue }.reduce(0) { $0 + (words[$1] ?? 0) }
        }
        func samples(_ group: Voice) -> [VoiceSample] {
            (members[group] ?? []).compactMap { voice in
                centers[voice].map {
                    VoiceSample(
                        print: $0.print, seconds: $0.seconds,
                        source: voice.track == MeetingSegment.Track.mic.rawValue ? .microphone : .call)
                }
            }
        }
        let people = members.keys.filter { numbers[$0] != nil }
        let sounds = Dictionary(uniqueKeysWithValues: people.map { ($0, samples($0)) })
        func seconds(_ group: Voice) -> Double { sounds[group]?.reduce(0) { $0 + $1.seconds } ?? 0 }

        var answers: [Voice: Answer] = [:]
        for (voice, answer) in knowledge.answers { answers[person(voice)] = answer }

        // The owner.
        let microphone = people.filter { total($0, .mic) > 2 * total($0, .system) || (total($0, .mic) == 0 && $0.track == 0) }
        var view = View()
        var mine = Set(answers.filter { $0.value == .me }.keys)
        let spoken = Double(max(1, microphone.reduce(0) { $0 + total($1, .mic) }))
        let here = microphone.filter {
            answers[$0] == nil && (Double(total($0, .mic)) / spoken >= tuning.asideShare || seconds($0) >= tuning.asideSeconds)
        }
        if mine.isEmpty, !knowledge.noneIsMe {
            if let owner = decider.owner {
                let ranked = people.filter { answers[$0] == nil }.compactMap { group -> (Voice, Float)? in
                    guard let score = VoiceDecider.printScore(sounds[group] ?? [], owner) else { return nil }
                    return (group, score + (microphone.contains(group) ? tuning.hint : -tuning.hint))
                }.sorted { $0.1 > $1.1 }
                let runnerUp = ranked.dropFirst().first?.1 ?? -1
                if let held = me.map(person), let now = ranked.first(where: { $0.0 == held }), now.1 >= tuning.maybe,
                    ranked[0].0 == held || ranked[0].1 - now.1 < tuning.lead
                {
                    mine = [held]
                } else if let best = ranked.first, seconds(best.0) >= tuning.leastSeconds,
                    best.1 >= tuning.sure || (microphone.contains(best.0) && ranked.count > 1 && best.1 >= tuning.maybe && best.1 - runnerUp >= tuning.lead)
                {
                    mine = [best.0]
                }
            } else if here.count == 1, answers.values.allSatisfy({ $0 != .me }) {
                mine = [here[0]]
            } else if here.count > 1 {
                view.askMe = here.sorted { numbers[$0]! < numbers[$1]! }.map { "s\(numbers[$0]!)" }
            }
        }
        me = mine.first

        // Everyone else.
        let others = people.filter { !mine.contains($0) }
        var names: [Voice: String] = [:]
        for group in others { if case .name(let name)? = answers[group] { names[group] = name } }
        let given = Set(names.keys)
        var taken = Set(names.values.map(VocabularyText.key))
        let open = others.filter { names[$0] == nil }
        let keyed = Dictionary(uniqueKeysWithValues: open.map { ($0.key, sounds[$0] ?? []) }).filter { !$0.value.isEmpty }
        let match = decider.match(keyed)
        for group in open.sorted(by: { numbers[$0]! < numbers[$1]! }) {
            // A name already on the screen stays while it still fits.
            // Kept by voice: who belongs together can still change.
            let before = (members[group] ?? []).filter { named[$0] != nil }.max { (words[$0] ?? 0, $1.channel) < (words[$1] ?? 0, $0.channel) }
            if let held = before.flatMap({ named[$0] }), !taken.contains(VocabularyText.key(held)),
                match.sure[group.key]?.name ?? held == held,
                let person = decider.people.first(where: { $0.name == held }),
                let score = VoiceDecider.printScore(sounds[group] ?? [], person.profile), score >= tuning.maybe
            {
                names[group] = held
                taken.insert(VocabularyText.key(held))
            }
        }
        for group in open where names[group] == nil {
            if let person = match.sure[group.key], taken.insert(VocabularyText.key(person.name)).inserted { names[group] = person.name }
        }
        // Someone heard on the microphone and on the call is one person, also
        // before the two sound alike enough to be joined.
        func tracks(_ group: Voice) -> Set<Int> { Set((members[group] ?? []).map(\.track)) }
        for group in open where names[group] == nil && seconds(group) >= tuning.enough {
            let ranked = decider.people.compactMap { person in
                VoiceDecider.printScore(sounds[group] ?? [], person.profile).map { (person.name, $0) }
            }.sorted { $0.1 > $1.1 }
            guard let best = ranked.first, best.1 >= tuning.sure, best.1 - (ranked.dropFirst().first?.1 ?? -1) >= tuning.lead,
                let twin = names.first(where: { $0.value == best.0 && !given.contains($0.key) })?.key, tracks(twin).isDisjoint(with: tracks(group))
            else { continue }
            names[group] = best.0
        }
        named = [:]
        for (group, name) in names where !given.contains(group) { for voice in members[group] ?? [] { named[voice] = name } }
        // One name typed, one other voice.
        let callers = others.filter { !microphone.contains($0) || total($0, .system) > 0 }
        if let only = knowledge.onlyTyped, others.count == 1, let one = callers.first, names[one] == nil,
            !taken.contains(VocabularyText.key(only))
        {
            names[one] = only
        }

        func key(_ group: Voice) -> String { mine.contains(group) ? MeetingSegment.me : "s\(numbers[group]!)" }
        for (group, name) in names { view.names[key(group)] = name }
        view.given = Set(given.map(key)).union(answers.contains { $0.value == .me } ? [MeetingSegment.me] : [])
        for group in open where names[group] == nil {
            if let person = match.maybe[group.key], !taken.contains(VocabularyText.key(person.name)) { view.suggestions[key(group)] = person.name }
        }
        for group in people { view.voices[key(group), default: []] += (members[group] ?? []).sorted { ($0.track, $0.channel) < ($1.track, $1.channel) } }

        // The lines.
        let microphoneSet = Set(microphone)
        var lines: [MeetingSegment] = []
        for id in order {
            for piece in pieces[id] ?? [] {
                var line = piece.segment
                line.speaker = piece.voice.map { key(person($0)) } ?? Self.pending
                view.lineVoices[line.id] = piece.voice
                line.echo = likelyEchoes.contains(id) && line.speaker != MeetingSegment.me
                lines.append(line)
            }
        }
        // Someone from the call, on the microphone, is the loudspeaker.
        let callLines = Dictionary(grouping: lines.filter { $0.track == .system }.sorted { $0.start < $1.start }, by: \.speaker)
        for index in lines.indices where lines[index].track == .mic {
            let line = lines[index]
            guard let voice = Voice(key: line.speaker) ?? view.voices[line.speaker]?.first, !microphoneSet.contains(person(voice)),
                line.speaker != MeetingSegment.me, line.speaker != Self.pending
            else { continue }
            // The last line that starts before this one ends; lines of one speaker do not overlap.
            let theirs = callLines[line.speaker] ?? []
            var (low, high) = (0, theirs.count)
            while low < high {
                let middle = (low + high) / 2
                if theirs[middle].start < line.end + 0.6 { low = middle + 1 } else { high = middle }
            }
            if low > 0, theirs[low - 1].end > line.start - 0.6 {
                lines[index].echo = true
            }
        }
        view.segments = lines.sorted { ($0.start, $0.track.rawValue) < ($1.start, $1.track.rawValue) }
        view.behind = behind
        return view
    }

    /// The voice that said most.
    func main(of voices: [Voice]) -> Voice? {
        voices.max { (words[$0] ?? 0, $1.track, $1.channel) < (words[$1] ?? 0, $0.track, $0.channel) }
    }

    /// How far every line of a recording has its voices, by track.
    var settledUntil: [Int: Double] {
        order.filter(credited.contains).compactMap { pieces[$0]?.last?.segment }.reduce(into: [:]) { out, last in
            out[last.track.rawValue] = max(out[last.track.rawValue] ?? 0, last.end)
        }
    }

    /// Where a voice talked so far, to find it again after the call.
    func spots(of voices: [Voice]) -> [Meeting.Spot] {
        let wanted = Set(voices.map(person))
        return order.flatMap { pieces[$0] ?? [] }.filter { $0.voice.map { wanted.contains(person($0)) } ?? false }
            .map { Meeting.Spot(track: $0.segment.track.rawValue, start: $0.segment.start, end: $0.segment.end) }
    }
}
