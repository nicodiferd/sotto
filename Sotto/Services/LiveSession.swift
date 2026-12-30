import Foundation

/// Live names for one running meeting. It follows the recordings on disk at
/// its own pace, so the recording never waits for it, and everything it
/// knows can be thrown away: the pass after the call does without.
@MainActor
final class LiveSession {
    let meetingID: String
    private let voices: SpeakerSeparator
    /// The transcript lines and word times saved so far.
    private let transcript: () -> [MeetingSegment]
    private let wordTimes: (String) -> [WordTime]
    private let knowledge: () -> LiveNamer.Knowledge

    private var namer = LiveNamer()
    private(set) var view = LiveNamer.View()
    private(set) var answers: [LiveNamer.Voice: LiveNamer.Answer] = [:]
    private(set) var noneIsMe = false
    /// Stands in for listening, in the practice copy and its test: what was heard after so many seconds.
    var pretend: (@MainActor (Double) -> [LiveEar.Heard])?
    /// The work that keeps this session up to date.
    var loop: Task<Void, Never>?
    private var times: [String: [WordTime]] = [:]
    private var heard: [LiveEar.Heard] = []
    /// First ideas from single lines, until the line is settled.
    private var hints: [String: [[Float]]] = [:]
    private var seen = Seen()
    private var isLooking = false
    private var isStale = false

    /// What the view was last worked out from.
    private struct Seen: Equatable {
        var known: [Double] = []
        var lines = 0
        var echoes = 0
        var typed: String?
        var people = 0
        var hints = 0
    }

    /// Audio listened to in one go. Short, so a dictation gets its turn.
    static let step = 11.0

    init(
        meetingID: String, voices: SpeakerSeparator, transcript: @escaping () -> [MeetingSegment],
        wordTimes: @escaping (String) -> [WordTime], knowledge: @escaping () -> LiveNamer.Knowledge
    ) {
        self.meetingID = meetingID
        self.voices = voices
        self.transcript = transcript
        self.wordTimes = wordTimes
        self.knowledge = knowledge
    }

    func open(_ files: [(track: MeetingSegment.Track, url: URL)], vault: Vault) async throws {
        guard pretend == nil else { return }
        try await voices.follow(meetingID, files, vault: vault)
    }

    /// Listens to what is new and updates the names. `recorded` is how long
    /// the recording is by now. True when there is more to catch up on.
    @discardableResult
    func advance(recorded: Double) async throws -> Bool {
        let before = heard.map(\.read)
        if let pretend { heard = pretend(recorded) } else { heard = try await voices.hearMore(meetingID, seconds: Self.step) }
        await refresh(recorded: recorded)
        let read = heard.map(\.read)
        return zip(read, before).contains { $0 - $1 >= Self.step * 0.9 }
    }

    /// Looks at the lines again, for example after one was added. One look at
    /// a time; whatever comes in meanwhile is taken up right after.
    func refresh(recorded: Double) async {
        // Both sides are read in step, and one of them may not exist at all.
        view.behind = max(0, recorded - (heard.map(\.read).max() ?? 0))
        isStale = true
        guard !isLooking else { return }
        isLooking = true
        defer { isLooking = false }
        while isStale {
            isStale = false
            await look()
        }
    }

    private func look() async {
        let lines = transcript()
        for line in lines where times[line.id] == nil { times[line.id] = wordTimes(line.id) }
        let (all, known, words, ideas) = (heard, current(), times, hints)
        let now = Seen(
            known: heard.map(\.known), lines: lines.count, echoes: lines.filter(\.echo).count, typed: known.onlyTyped,
            people: known.decider.people.count, hints: ideas.count)
        guard now != seen else { return }
        seen = now
        let behind = view.behind
        let copy = namer
        let (next, shown) = await Task.detached(priority: .utility) {
            var next = copy
            next.add(lines)
            next.hear(all, words: words)
            for (id, parts) in ideas { next.hint(id, sounds: parts, tuning: known.decider.tuning) }
            let view = next.view(known, behind: behind)
            return (next, view)
        }.value
        namer = next
        // The user may have answered while this was being worked out.
        view = known.answers == answers && known.noneIsMe == noneIsMe ? shown : namer.view(current(), behind: behind)
        if hints.count > 50 { hints = hints.filter { !namer.isSettled($0.key) } }
    }

    /// A first idea of who said a line that was just transcribed.
    func hint(_ segment: MeetingSegment, _ samples: [Float], recorded: Double) async {
        let length = segment.end - segment.start
        if length >= 1.2, length <= 20 {
            // Two seconds are enough to notice a second voice in the line.
            let count = max(1, Int(length / 2))
            let spans = (0..<count).map { length / Double(count) * Double($0)..<length / Double(count) * Double($0 + 1) }
            if let parts = try? await voices.prints(samples, spans: spans).map(\.vector), !parts.isEmpty { hints[segment.id] = parts }
        }
        await refresh(recorded: recorded)
    }

    func finish() async -> [MeetingSegment.Track: VoiceTrack]? {
        if pretend != nil { return Dictionary(uniqueKeysWithValues: heard.map { ($0.track, $0.voices) }) }
        return await voices.finishFollowing(meetingID)
    }
    func close() async { await voices.stopFollowing(meetingID) }

    private func current() -> LiveNamer.Knowledge {
        var known = knowledge()
        known.answers = answers
        known.noneIsMe = noneIsMe
        return known
    }

    /// Who said these words, from what was heard so far. Nil until the voices are known that far.
    func voices(for words: [WordTime], on track: MeetingSegment.Track) -> [LiveNamer.Voice?]? {
        guard let ear = heard.first(where: { $0.track == track }), let last = words.last, last.end <= ear.known else { return nil }
        return WordCredit.voices(for: words, in: ear.voices).map { $0.map { LiveNamer.Voice(track, $0) } }
    }

    // MARK: Answers

    /// Names a voice for its earlier and later lines. Nil takes the answer
    /// back. The answer belongs to the voice of the line the user clicked, or
    /// the one that said most: should Sotto have taken two people for one, the
    /// other does not keep the name.
    func answer(_ voices: [LiveNamer.Voice], clicked: LiveNamer.Voice? = nil, _ answer: LiveNamer.Answer?) {
        guard let main = clicked ?? namer.main(of: voices) else { return }
        for voice in voices { answers[voice] = nil }
        // Only one voice at a time is the user's.
        if answer == .me { answers = answers.filter { $0.value != .me } }
        answers[main] = answer
        if answer == .me { noneIsMe = false }
        view = namer.view(current(), behind: view.behind)
    }

    func sayNoneIsMe() {
        noneIsMe = true
        view = namer.view(current(), behind: view.behind)
    }

    /// How far the lines are settled, for the pass after the call.
    var settledUntil: [Int: Double] { namer.settledUntil }

    /// The answers in a form that outlives the session.
    var liveNames: [Meeting.LiveName] {
        Dictionary(grouping: answers.keys) { answers[$0]! }.map { answer, voices in
            switch answer {
            case .me: return .init(name: "", isMe: true, spots: namer.spots(of: voices))
            case .name(let name): return .init(name: name, isMe: false, spots: namer.spots(of: voices))
            }
        }.sorted { ($0.isMe ? 0 : 1, $0.name) < ($1.isMe ? 0 : 1, $1.name) }
    }
}
