import Foundation

/// A pretend meeting for the practice copy: made-up lines on a clock, with
/// made-up voices behind them. The live names are worked out by the same code
/// as in a real one, so answers and names behave as they would. No sound is
/// recorded or played, and no model listens. Everyone in here is invented.
@MainActor
enum PracticeMeeting {
    enum Who: Int { case owner = 4, guest, priya, stranger, ilse, bram, aside }

    struct Turn {
        var who: Who
        var start: Double
        var end: Double
        var text: String
        var track: MeetingSegment.Track { who == .owner || who == .guest ? .mic : .system }
        /// The place of the voice in its recording.
        var channel: Int {
            switch who {
            case .owner, .priya, .ilse: return 0
            case .guest, .stranger, .bram: return 1
            case .aside: return 2
            }
        }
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

    /// While this lasts, the microphone counts as gone.
    static let microphoneGone = 27.5..<47.5

    static func print(_ who: Who) -> [Float] {
        // Said too little to judge, and sounds a little like Ilse.
        if who == .aside { return VoicePrints.normalized(zip(VoiceTests.voice(Who.ilse.rawValue), VoiceTests.voice(2)).map { $0 * 0.6 + $1 * 0.8 }) }
        return VoiceTests.voice(who.rawValue)
    }

    /// Priya, as Sotto knows her from earlier calls.
    static var priya: VocabularyTerm {
        var term = VocabularyTerm(text: "Priya", aliases: ["Pria"], kind: .person, note: "plans the ferries")
        term.updateVoice { $0.add([VoiceSample(print: print(.priya), seconds: 60, source: .call)]) }
        return term
    }

    /// The user reading aloud.
    static func ownVoice(_ seconds: Double) -> VoiceSample { VoiceSample(print: print(.owner), seconds: seconds, source: .microphone) }

    /// What the voice models would have heard by now. They run a little late.
    static func heard(_ recorded: Double) -> [LiveEar.Heard] { heard(lines, until: max(0, recorded - 4)) }

    private static func heard(_ lines: [[Turn]], until known: Double) -> [LiveEar.Heard] {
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

    // MARK: A finished meeting with its recording

    static let shedID = "practice-shed"

    /// One stretch of it could not be transcribed, two short replies are of
    /// somebody who said too little to judge, and one part has several lines.
    static let shed: [[Turn]] = [
        [Turn(who: .owner, start: 0, end: 8, text: "The shed roof leaks again, right above the tool bench.")],
        [Turn(who: .ilse, start: 10, end: 20, text: "I saw it too, the two sheets by the door are cracked.")],
        [Turn(who: .aside, start: 21, end: 22.2, text: "Since the storm.")],
        [Turn(who: .bram, start: 23, end: 33, text: "I can replace them on Saturday if the rain stops.")],
        [Turn(who: .bram, start: 35, end: 45, text: "I will also bring the long ladder and the roof screws.")],
        [Turn(who: .owner, start: 47, end: 54, text: "Perfect, then I will clear the bench on Friday.")],
        [Turn(who: .aside, start: 55, end: 56.2, text: "Good idea.")],
        [Turn(who: .ilse, start: 57, end: 65, text: "The spare sheets are behind the greenhouse.")],
        [Turn(who: .ilse, start: 67, end: 75, text: "Take the thick ones, the thin ones cracked first.")],
        [Turn(who: .ilse, start: 77, end: 85, text: "And please close the door afterwards, the cat gets in.")],
    ]
    private static let missedLine = 4
    private static var tries = 0

    /// Puts it in the history, with a silent recording. Everything that would
    /// listen to the recording gets the made-up voices and words instead.
    static func addShed(to model: AppModel) {
        let store = model.store
        let id = shedID
        let files = [id + ".mic.sjournal", id + ".call.sjournal"]
        guard (try? store.beginMeeting(id: id, micFile: files[0], systemFile: files[1])) != nil else { return }
        for file in files {
            guard let writer = try? AudioJournalWriter(url: Paths.meetingAudioFile(file), vault: model.vault) else { continue }
            for _ in 0..<86 { try? writer.append([Float](repeating: 0, count: AudioJournal.sampleRate)) }
            writer.close()
        }
        let keys: [Who: String] = [.owner: MeetingSegment.me, .ilse: "s1", .aside: "s1", .bram: "s2"]
        var unsure: [String] = []
        for (index, line) in shed.enumerated() where index != missedLine {
            var (segment, words) = said(line, meeting: id)
            segment.speaker = keys[line[0].who]!
            store.addSegment(segment)
            store.saveWords(words, for: segment)
            if line[0].who == .aside { unsure.append(segment.id) }
        }
        store.updateMeeting(id) {
            $0.createdAt = Date().addingTimeInterval(-3 * 3_600)
            $0.duration = 86
            $0.status = .done
            $0.error = "Part of this meeting was not transcribed."
            $0.details.title = "Shed roof"
            $0.details.autoTitle = false
            $0.details.people = ["Ilse", "Bram"]
            $0.details.speakerNames = ["s1": "Ilse", "s2": "Bram"]
            $0.details.heard = [("s1", Who.ilse), ("s2", .bram), (MeetingSegment.me, .owner)].reduce(into: [:]) { heard, voice in
                heard[voice.0] = HeardVoice(samples: [
                    VoiceSample(print: print(voice.1), seconds: 20, source: voice.1 == .owner ? .microphone : .call, meetingID: id, speaker: voice.0)
                ])
            }
            $0.details.unsure = unsure
            $0.details.unclear = [.init(track: MeetingSegment.Track.mic.rawValue, start: 40, end: 80)]
            $0.details.missed = [.init(track: MeetingSegment.Track.system.rawValue, start: shed[missedLine][0].start, end: shed[missedLine][0].end)]
        }
        tries = 0
        let meetings = model.meetings
        // The first Try Again fails, the second works.
        meetings.savedTranscript = { track, start in
            guard track == .system, abs(start - shed[missedLine][0].start) < 0.05 else { return nil }
            tries += 1
            guard tries > 1 else { return nil }
            return .init(text: shed[missedLine][0].text, words: said(shed[missedLine], meeting: id).1)
        }
        meetings.savedSource = { [weak store] meeting, blank in
            // Long enough to see that something is going on.
            if Practice.isOn { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            let heard = meeting == shedID ? heard(shed, until: 86) : heard(lines, until: store?.meeting(meeting)?.duration ?? 0)
            var source = blank
            source.voices = heard.first { $0.track == blank.track }?.voices ?? VoiceTrack()
            return source.voices.count > 0 ? source : nil
        }
    }
}
