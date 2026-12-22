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
    /// The work that keeps this session up to date.
    var loop: Task<Void, Never>?
    private var times: [String: [WordTime]] = [:]
    private var heard: [LiveEar.Heard] = []
    /// First ideas from single lines, until the line is settled.
    private var hints: [String: [[Float]]] = [:]
    private var seen = Seen()

    /// What the view was last worked out from.
    private struct Seen: Equatable {
        var known: [Double] = []
        var lines = 0
        var echoes = 0
        var typed: String?
        var people = 0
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
        try await voices.follow(meetingID, files, vault: vault)
    }

    /// Listens to what is new and updates the names. `recorded` is how long
    /// the recording is by now. True when there is more to catch up on.
    @discardableResult
    func advance(recorded: Double) async throws -> Bool {
        let before = heard.map(\.read)
        heard = try await voices.hearMore(meetingID, seconds: Self.step)
        await refresh(recorded: recorded)
        let read = heard.map(\.read)
        return zip(read, before).contains { $0 - $1 >= Self.step * 0.9 }
    }

    /// Looks at the lines again, for example after one was added.
    func refresh(recorded: Double) async {
        let lines = transcript()
        for line in lines where times[line.id] == nil { times[line.id] = wordTimes(line.id) }
        let (all, known, words) = (heard, current(), times)
        let behind = heard.isEmpty ? recorded : max(0, recorded - (heard.map(\.read).min() ?? 0))
        let now = Seen(known: heard.map(\.known), lines: lines.count, echoes: lines.filter(\.echo).count, typed: known.onlyTyped,
            people: known.decider.people.count)
        guard now != seen else {
            view.behind = behind
            return
        }
        seen = now
        var next = namer
        (next, view) = await Task.detached(priority: .utility) {
            next.add(lines)
            next.hear(all, words: words)
            let view = next.view(known, behind: behind)
            return (next, view)
        }.value
        namer = next
        // Lines that came in while this was being worked out keep their first idea.
        for (id, parts) in hints { namer.hint(id, sounds: parts, tuning: known.decider.tuning) }
        if hints.count > 50 { hints = hints.filter { !namer.isSettled($0.key) } }
        // The user may have answered while this was being worked out.
        if known.answers != answers || known.noneIsMe != noneIsMe { view = namer.view(current(), behind: behind) }
    }

    /// A first idea of who said a line that was just transcribed.
    func hint(_ segment: MeetingSegment, _ samples: [Float]) async {
        let length = segment.end - segment.start
        guard length >= 1.2, length <= 20 else { return }
        // Two seconds are enough to notice a second voice in the line.
        let count = max(1, Int(length / 2))
        let spans = (0..<count).map { length / Double(count) * Double($0)..<length / Double(count) * Double($0 + 1) }
        guard let parts = try? await voices.prints(samples, spans: spans).map(\.vector), !parts.isEmpty else { return }
        hints[segment.id] = parts
        namer.add([segment])
        namer.hint(segment.id, sounds: parts, tuning: current().decider.tuning)
        view = namer.view(current(), behind: view.behind)
    }

    func finish() async -> [MeetingSegment.Track: VoiceTrack]? { await voices.finishFollowing(meetingID) }
    func close() async { await voices.stopFollowing(meetingID) }

    private func current() -> LiveNamer.Knowledge {
        var known = knowledge()
        known.answers = answers
        known.noneIsMe = noneIsMe
        return known
    }

    // MARK: Answers

    /// Names a voice for its earlier and later lines. Nil takes the answer back.
    func answer(_ speaker: String, _ answer: LiveNamer.Answer?) {
        guard let voices = view.voices[speaker] else { return }
        // Only one voice at a time is the user's.
        if answer == .me { answers = answers.filter { $0.value != .me } }
        for voice in voices { answers[voice] = answer }
        if answer == .me { noneIsMe = false }
        view = namer.view(current(), behind: view.behind)
    }

    func sayNoneIsMe() {
        noneIsMe = true
        view = namer.view(current(), behind: view.behind)
    }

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
