import Foundation

/// A pretend meeting for the practice copy: made-up lines on a clock, with
/// made-up voices behind them. The live names are worked out by the same code
/// as in a real one, so answers and names behave as they would. No sound is
/// recorded or played, and no model listens. Everyone in here is invented.
@MainActor
enum PracticeMeeting {
    enum Who: Int { case owner = 4, guest, priya, stranger }

    struct Turn {
        var who: Who
        var start: Double
        var end: Double
        var text: String
        var track: MeetingSegment.Track { who == .owner || who == .guest ? .mic : .system }
        /// The place of the voice in its recording.
        var channel: Int { who == .owner || who == .priya ? 0 : 1 }
    }

    /// Each line is one saved line of the transcript; the one with two turns
    /// has to be cut where the speaker changes.
    ///
    /// Two people share the microphone, so Sotto asks which one is the user.
    /// Priya is known, but her first words are too short to be sure. The
    /// fourth voice stays without a name.
    static let lines: [[Turn]] = [
        [Turn(who: .owner, start: 1, end: 8, text: "Let me share the printed seating plan first, then we go through it together.")],
        [Turn(who: .guest, start: 9, end: 16, text: "I have a copy here as well, with the new tables marked in green.")],
        [Turn(who: .priya, start: 17, end: 20, text: "Morning, I am on the ferry.")],
        [Turn(who: .owner, start: 21, end: 26, text: "No problem, we will keep it short.")],
        [Turn(who: .stranger, start: 27, end: 36, text: "The kitchen can serve sixty people, but only when the starters are cold.")],
        [Turn(who: .priya, start: 37, end: 48, text: "Cold starters are fine with me. I will send the ferry times for the guests tonight.")],
        [Turn(who: .guest, start: 49, end: 56, text: "On page two there is the part about the music, that is still open.")],
        [
            Turn(who: .stranger, start: 57, end: 62, text: "The band wants to know by Friday."),
            Turn(who: .priya, start: 62.2, end: 67, text: "Then let us decide now, I vote for the band."),
        ],
        [Turn(who: .owner, start: 68, end: 74, text: "Agreed, we take the band. I will call them this afternoon.")],
        [Turn(who: .stranger, start: 75, end: 83, text: "Good. I will order the starters for sixty and send you the bill.")],
        [Turn(who: .guest, start: 84, end: 90, text: "And I will print the final plan on Thursday.")],
    ]

    static func print(_ who: Who) -> [Float] { VoiceTests.voice(who.rawValue) }

    /// Priya, as Sotto knows her from earlier calls.
    static var priya: VocabularyTerm {
        var term = VocabularyTerm(text: "Priya", aliases: ["Pria"], kind: .person, note: "plans the ferries")
        term.updateVoice { $0.add([VoiceSample(print: print(.priya), seconds: 60, source: .call)]) }
        return term
    }

    /// The user reading aloud.
    static func ownVoice(_ seconds: Double) -> VoiceSample { VoiceSample(print: print(.owner), seconds: seconds, source: .microphone) }

    /// What the voice models would have heard by now. They run a little late.
    static func heard(_ recorded: Double) -> [LiveEar.Heard] {
        let known = max(0, recorded - 4)
        return [MeetingSegment.Track.mic, .system].map { track in
            let turns = lines.joined().filter { $0.track == track }
            let talk = Dictionary(grouping: turns, by: \.channel).sorted { $0.key < $1.key }.map { channel, turns in
                (channel: channel, print: print(turns[0].who), spans: turns.map { $0.start..<$0.end })
            }
            return LiveTests.heard(track, until: known, talk)
        }
    }

    /// One line as the transcript saves it, with its word times.
    static func said(_ line: [Turn], meeting: String) -> (MeetingSegment, [WordTime]) {
        let start = line[0].start
        var words: [WordTime] = []
        for turn in line {
            words += VoiceTests.said(turn.track, turn.start, turn.end, turn.text).1.map {
                WordTime(start: turn.start - start + $0.start, end: turn.start - start + $0.end)
            }
        }
        let segment = VoiceTests.said(
            line[0].track, start, line[line.count - 1].end, line.map(\.text).joined(separator: " "), meeting: meeting).0
        return (segment, words)
    }
}
