import Foundation
import SwiftUI

/// Checks for telling people apart by voice. Made-up voices, no audio and no
/// models, so every rule is tested exactly. Called from `SelfTest`.
@MainActor
enum VoiceTests {
    typealias Check = (String, Bool, String) -> Void

    static func run(_ model: AppModel, check: Check) {
        words(check)
        deciding(check)
        profiles(check)
        owner(check)
        cadence(check)
        clues(check)
        calls(check)
        storage(model, check)
        corrections(model, check)
    }

    // MARK: Made-up voices

    /// Unit vectors that share nothing, or `mix` of a neighbour.
    static func voice(_ number: Int, mix: Float = 0) -> [Float] {
        var out = [Float](repeating: 0, count: 16)
        out[number] = 1 - mix
        out[(number + 8) % 16] = mix
        return VoicePrints.normalized(out)
    }

    /// A recording where voices talk at the given times.
    static func track(_ seconds: Double, _ talk: [(voice: Int, print: [Float], spans: [Range<Double>])]) -> VoiceTrack {
        var track = VoiceTrack()
        let frames = Int(seconds / VoiceTrack.frame)
        for entry in talk {
            while track.activity.count <= entry.voice {
                track.activity.append([UInt8](repeating: 0, count: frames))
                track.prints.append([])
            }
            for span in entry.spans {
                for index in Int(span.lowerBound / VoiceTrack.frame)..<min(frames, Int(span.upperBound / VoiceTrack.frame)) {
                    track.activity[entry.voice][index] = 240
                }
                track.prints[entry.voice].append(.init(start: span.lowerBound, end: span.upperBound, vector: entry.print))
            }
        }
        return track
    }

    /// A segment whose words are spread evenly over its length.
    static func said(_ track: MeetingSegment.Track, _ start: Double, _ end: Double, _ text: String, meeting: String = "m")
        -> (MeetingSegment, [WordTime])
    {
        let count = WordTime.split(text).count
        let step = (end - start) / Double(count)
        return (
            MeetingSegment(
                id: UUID().uuidString, meetingID: meeting, track: track,
                speaker: track == .mic ? MeetingSegment.me : MeetingSegment.them, start: start, end: end, text: text),
            (0..<count).map { WordTime(start: Double($0) * step + 0.02, end: Double($0 + 1) * step - 0.02) }
        )
    }

    static func source(_ track: MeetingSegment.Track, _ voices: VoiceTrack, _ parts: [(MeetingSegment, [WordTime])])
        -> VoiceDecider.Source
    {
        .init(
            track: track, voices: voices, segments: parts.map(\.0),
            words: Dictionary(uniqueKeysWithValues: parts.map { ($0.0.id, $0.1) }))
    }

    static func profile(_ print: [Float], _ source: VoiceSample.Source = .dictation) -> VoiceProfile {
        VoiceProfile(samples: [VoiceSample(print: print, seconds: 30, source: source)])
    }

    // MARK: Words

    private static func words(_ check: Check) {
        let timed = [("we", 0.0), ("use", 0.4), ("simple", 0.8), ("finsink", 1.2), ("now", 1.8)]
            .map { (text: $0.0, time: WordTime(start: $0.1, end: $0.1 + 0.3)) }
        let same = WordTime.align("we use simple finsink now", to: timed, length: 2.2)
        check("every word keeps its time", same == timed.map(\.time), "")
        let changed = WordTime.align("we use SimpleFIN now", to: timed, length: 2.2)
        check("a dictionary word gets the time of what it replaced",
            changed.count == 4 && changed[0].start == 0 && changed[2].start >= 0.7 && changed[2].end <= 1.8 && changed[3].start == 1.8,
            "\(changed)")
        check("words with no times still get one each", WordTime.align("a b c", to: [], length: 3).count == 3, "")
    }

    // MARK: Who said what

    private static func deciding(_ check: Check) {
        let ana = voice(0), ben = voice(1), cho = voice(2), mine = voice(3)

        // Two people on one microphone, the change inside one segment.
        let room = track(40, [
            (0, mine, [0..<3.6, 12..<20]), (1, ana, [3.6..<12, 24..<34]),
        ])
        let first = said(.mic, 0, 8, "so that is the plan yes but who tells the client")
        let second = said(.mic, 12, 16, "I will do that today")
        let third = said(.mic, 24, 30, "great then we are done")
        var decider = VoiceDecider()
        decider.owner = profile(mine)
        let two = decider.decide([source(.mic, room, [first, second, third])], meetingID: "m")
        let pieces = two.splits[first.0.id] ?? []
        check("two people on one microphone are two people",
            two.labels[second.0.id]?.speaker == MeetingSegment.me && two.labels[third.0.id]?.speaker == MeetingSegment.them,
            "\(two.labels.values.map(\.speaker))")
        check("a speaker change inside a segment cuts it there",
            pieces.map(\.segment.speaker) == [MeetingSegment.me, MeetingSegment.them]
                && pieces.first?.segment.text == "so that is the plan" && pieces.last?.segment.text == "yes but who tells the client",
            pieces.map(\.segment.text).joined(separator: " | "))
        check("cutting keeps every word, in order",
            pieces.map(\.segment.text).joined(separator: " ") == first.0.text && pieces.flatMap(\.words).count == 11, "")
        check("the outer edges and the id stay",
            pieces.first?.segment.id == first.0.id && pieces.first?.segment.start == 0 && pieces.last?.segment.end == 8, "")
        check("me is decided by voice, not by the microphone", two.meByVoice, "")

        // Without the owner's voice: as before, the microphone is me.
        var unsure = decider
        unsure.owner = nil
        let old = unsure.decide([source(.mic, room, [first, second, third])], meetingID: "m")
        check("several voices with an unknown owner stay apart, and nobody is me",
            Set(old.labels.values.map(\.speaker)) == ["s1", "s2"] && old.splits.count == 1 && !old.meByVoice, "")
        check("the owner is asked which one is theirs", old.askMe == ["s1", "s2"] && old.likelyMe == nil, "\(old.askMe)")
        unsure.ownerHint = profile(VoicePrints.normalized([0, 0, 0.6, 0.9]) + [Float](repeating: 0, count: 12))
        let hinted = unsure.decide([source(.mic, room, [first, second, third])], meetingID: "m")
        check("a likely voice is only pointed out", hinted.likelyMe == "s1" && hinted.askMe.count == 2 && !hinted.labels.values.contains { $0.speaker == MeetingSegment.me }, "")
        let single = unsure.decide(
            [source(.mic, track(40, [(0, mine, [0..<20])]), [said(.mic, 0, 10, "only me in this room")]),
             source(.system, track(40, [(0, ana, [20..<36])]), [said(.system, 20, 30, "and me on the call")])], meetingID: "m")
        check("one voice at the microphone is still me, without asking",
            Set(single.labels.values.map(\.speaker)) == [MeetingSegment.me, MeetingSegment.them] && single.askMe.isEmpty, "")
        // Someone here whose voice also shows up for a moment on the call.
        let scrap = unsure.decide(
            [source(.mic, track(80, [(0, mine, [0..<30]), (1, ben, [32..<60])]), [
                said(.mic, 0, 25, "a long line from the owner in the room with many words in it for good measure"),
                said(.mic, 32, 58, "and a long line from the colleague next to them with many words in it as well"),
            ]), source(.system, track(80, [(0, ana, [60..<78]), (1, voice(3, mix: 0.2), [30..<34])]), [
                said(.system, 30.2, 33, "in it"), said(.system, 60, 76, "and the caller says something longer than that"),
            ])], meetingID: "m")
        check("a scrap of someone on the call does not decide who is me", scrap.askMe.count == 2 && !scrap.labels.values.contains { $0.speaker == MeetingSegment.me }, "\(scrap.askMe)")

        // Someone else at the Mac.
        let guest = decider.decide(
            [source(.mic, track(40, [(0, ben, [0..<20])]), [said(.mic, 0, 10, "hello I am borrowing this")])], meetingID: "m")
        check("another voice alone at the microphone is not me", guest.labels.values.first?.speaker == MeetingSegment.them, "")

        // The owner joined the call from another device.
        let away = decider.decide(
            [source(.system, track(60, [(0, mine, [0..<15]), (1, ben, [20..<40])]), [
                said(.system, 0, 10, "it is me on the phone"), said(.system, 20, 30, "good to hear you"),
            ])], meetingID: "m")
        check("the owner is found on the call too",
            Set(away.labels.values.map(\.speaker)) == [MeetingSegment.me, MeetingSegment.them], "")

        // Known, stranger, look-alike.
        decider.people = [
            .init(id: "a", name: "Ana", profile: profile(ana, .call)), .init(id: "b", name: "Ben", profile: profile(ben, .call)),
        ]
        let call = track(90, [(0, voice(0, mix: 0.2), [0..<20]), (1, cho, [25..<45]), (2, voice(1, mix: 0.6), [50..<70])])
        let lines = [
            said(.system, 0, 10, "this is the first voice here"), said(.system, 25, 35, "and a second one now"),
            said(.system, 50, 60, "then the third one talks"),
        ]
        let named = decider.decide([source(.system, call, lines)], meetingID: "m")
        check("a known voice is named", named.names["s1"] == "Ana", "\(named.names)")
        check("a stranger is left unnamed", named.names["s2"] == nil && named.suggestions["s2"] == nil, "")
        check("a voice that is only somewhat alike is a question",
            named.names["s3"] == nil && named.suggestions["s3"]?.name == "Ben", "\(named.suggestions)")
        let twins = VoiceDecider(people: [
            .init(id: "a", name: "Ana", profile: profile(VoicePrints.normalized([1, 0.2, 0]))),
            .init(id: "b", name: "Ben", profile: profile(VoicePrints.normalized([0.2, 1, 0]))),
        ]).match(["s1": [VoiceSample(print: [0.72, 0.7, 0], seconds: 30, source: .call)]])
        check("a voice close to two people is never named", twins.sure.isEmpty, "")
        let brief = decider.match(["s1": [VoiceSample(print: ana, seconds: 2, source: .call)]])
        check("two seconds of speech never name anyone", brief.sure.isEmpty && brief.maybe["s1"]?.name == "Ana", "")
        let other = decider.match(["s1": [VoiceSample(print: ana, model: "another-model", seconds: 30, source: .call)]])
        check("prints of different models are never compared", other.sure.isEmpty && other.maybe.isEmpty, "")

        // The names typed are not a limit.
        decider.typed = ["Ana"]
        decider.expected = ["ana"]
        check("more voices than names typed stay apart",
            Set(decider.decide([source(.system, call, lines)], meetingID: "m").labels.values.map(\.speaker)).count == 3, "")
        let notAna = decider.decide(
            [source(.system, track(40, [(0, cho, [0..<20])]), [said(.system, 0, 10, "Ana could not make it today")])], meetingID: "m")
        check("a typed name is not given to a voice that is clearly someone else",
            notAna.labels.values.first?.speaker == "s1", "\(notAna.labels.values.map(\.speaker))")

        var invited = Meeting(id: "i", createdAt: Date())
        invited.details.people = ["Dana"]
        check("one typed name is the one other voice", invited.name(for: MeetingSegment.them) == "Dana", "")
        invited.details.peopleFromCalendar = true
        check("a calendar attendee is a hint, not a name", invited.name(for: MeetingSegment.them) == "Them", "")
        let half = VoiceDecider(owner: profile(mine)).decide(
            [source(.system, track(40, [(0, VoicePrints.normalized([0, 0, 0.95, 0.75]) + [Float](repeating: 0, count: 12), [0..<20])]), [
                said(.system, 0, 10, "only somewhat like the owner")
            ])], meetingID: "m")
        check("a lone caller somewhat like me is not me", half.labels.values.first?.speaker == MeetingSegment.them, "")

        // A call on speakers.
        decider.typed = []
        let micVoices = track(60, [(0, mine, [0..<10, 30..<38]), (1, voice(1, mix: 0.25), [12.1..<22.1])])
        let callVoices = track(60, [(0, ben, [12..<22])])
        let leak = said(.mic, 12.1, 20, "the numbers look fine this week")
        let real = said(.mic, 30, 36, "the numbers look fine this week")
        let theirs = said(.system, 12, 20, "the numbers look fine this week")
        let speakers = decider.decide(
            [source(.mic, micVoices, [said(.mic, 0, 8, "how are the numbers"), leak, real]), source(.system, callVoices, [theirs])],
            meetingID: "m")
        check("the call coming out of the speakers is one person, hidden on the microphone",
            speakers.labels[leak.0.id]?.echo == true
                && speakers.labels[leak.0.id]?.speaker == speakers.labels[theirs.0.id]?.speaker, "")
        check("the owner repeating the same words is not an echo",
            speakers.labels[real.0.id]?.echo == false && speakers.labels[real.0.id]?.speaker == MeetingSegment.me, "")

        // Overlap and short replies.
        let busy = track(20, [(0, ana, [0..<10]), (1, ben, [4..<4.4, 12..<12.6])])
        let long = said(.system, 0, 10, "one two three four five six seven eight nine ten")
        let reply = said(.system, 12, 12.6, "yeah")
        let short = VoiceDecider().decide([source(.system, busy, [long, reply])], meetingID: "m")
        check("a word talked over stays in its sentence", short.splits[long.0.id] == nil, "")

        // Turns the first model gave to the wrong voice.
        var swapped = track(100, [(0, ana, [0..<10, 20..<30, 40..<50, 60..<70]), (1, ben, [10..<20, 30..<40, 50..<60])])
        swapped.prints[0][3].vector = ben
        swapped.recheck()
        check("a turn that sounds like another voice is moved there",
            swapped.activity[1][Int(65 / VoiceTrack.frame)] >= 128 && swapped.activity[0][Int(65 / VoiceTrack.frame)] == 0
                && swapped.prints.map(\.count) == [3, 4], "\(swapped.prints.map(\.count))")
    }

    // MARK: Profiles

    private static func profiles(_ check: Check) {
        var old = VocabularyTerm(text: "Ana", kind: .person)
        old.voice = voice(0)
        old.voiceCount = 3
        check("a print saved before profiles still names its owner",
            VoiceDecider(people: [.init(id: old.id, name: "Ana", profile: old.voiceProfile)])
                .match(["s1": [VoiceSample(print: voice(0, mix: 0.1), seconds: 30, source: .call)]]).sure["s1"]?.name == "Ana", "")
        old.updateVoice { $0.add([VoiceSample(print: voice(0), seconds: 20, source: .call, meetingID: "x", speaker: "s1")]) }
        let again = (try? JSONEncoder().encode(old)).flatMap { try? JSONDecoder().decode(VocabularyTerm.self, from: $0) }
        check("an old print moves into the profile and survives saving",
            again?.profile?.samples.count == 2 && again?.voice == nil && again?.voiceProfile.samples.first?.source == .earlier, "")
        old.updateVoice { $0.remove(meeting: "x", speaker: "s1") }
        check("what one meeting taught can be taken back", old.voiceProfile.samples.count == 1, "")

        var many = VoiceProfile()
        for index in 0..<40 {
            many.add([VoiceSample(print: voice(0), seconds: Double(index), source: index < 35 ? .call : .microphone, meetingID: "\(index)", speaker: "s1")])
        }
        check("a profile stays small and keeps every kind of hearing",
            many.samples.count == VoiceProfile.limit && many.samples.filter { $0.source == .microphone }.count == 5, "")
        let garbled = Data(#"{"text":"Ana","kind":"person","profile":{"samples":"?"}}"#.utf8)
        check("an unreadable profile never costs the entry",
            (try? JSONDecoder().decode(VocabularyTerm.self, from: garbled))?.text == "Ana", "")
    }

    private static func owner(_ check: Check) {
        var owner = OwnerVoice()
        func dictation(_ print: [Float]) -> VoiceSample { VoiceSample(print: print, seconds: 9, source: .dictation) }
        owner.add(dictation(voice(3)))
        owner.add(dictation(voice(3, mix: 0.2)))
        check("two dictations are not enough to know the owner", owner.profile == nil, "")
        owner.add(dictation(voice(5)))
        owner.add(dictation(voice(3, mix: 0.1)))
        check("someone else dictating once does not become the owner",
            owner.profile?.samples.count == 3 && owner.samples.count == 4, "\(owner.profile?.samples.count ?? 0)")
        var chosen = OwnerVoice(samples: (0..<5).map { _ in dictation(voice(3)) })
        var pointed = dictation(voice(6))
        pointed.confirmed = true
        chosen.add(pointed)
        check("a voice I point out myself beats what was guessed from dictations",
            chosen.profile?.samples.map(\.confirmed) == [true], "")
        for _ in 0..<60 { owner.add(dictation(voice(3))) }
        check("the owner's voice stays small", owner.samples.count == OwnerVoice.limit, "")
        check("and drops the dictation that was not theirs",
            !owner.samples.contains { VoicePrints.similarity($0.print, voice(5)) > 0.9 }, "")
    }

    private static func cadence(_ check: Check) {
        // A 150 Hz buzz, louder and softer four times a second.
        let rate = Double(AudioJournal.sampleRate)
        let samples = (0..<Int(rate * 8)).map { index -> Float in
            let time = Double(index) / rate
            let level = 0.12 + 0.1 * sin(2 * .pi * 4 * time)
            return Float(level * (sin(2 * .pi * 150 * time) + 0.5 * sin(2 * .pi * 300 * time)))
        }
        let turn = (0..<16).map { Cadence.Word(text: "banana", start: Double($0) * 0.5, end: Double($0) * 0.5 + ($0 == 7 ? 0.1 : 0.45)) }
        let measured = Cadence.measure(samples: samples, spans: [0..<8], turns: [turn])
        check("pitch is measured", abs(measured.pitch - 12 * log2(150 / 55)) < 0.5, "\(measured.pitch)")
        check("loudness rhythm is measured", abs(measured.beat - 4) < 0.6, "\(measured.beat)")
        check("speaking rate and pauses are measured",
            measured.rate > 5.5 && measured.rate < 7 && abs(measured.pauseLength - 0.4) < 0.01, "\(measured.rate) \(measured.pauseLength)")
    }

    // MARK: Calls

    private static func calls(_ check: Check) {
        let start = Date(timeIntervalSince1970: 0)
        var typing = CallWatch()
        _ = typing.update(using: ["Chrome"], now: start)
        check("a browser that only listens is not a call", typing.update(using: ["Chrome"], now: start + 60).isEmpty, "")
        check("a browser that listens and plays is",
            typing.update(using: ["Chrome"], playing: ["Chrome"], now: start + 62) == [.callStarted(app: "Chrome")], "")
        check("a quiet moment does not end a browser call", typing.update(using: ["Chrome"], now: start + 64).isEmpty, "")
        check("more call apps are known",
            CallApps.name(for: "org.whispersystems.signal-desktop") == "Signal"
                && CallApps.name(for: "company.thebrowser.dia.helper") == "Dia" && CallApps.name(for: "com.spotify.client") == nil, "")
    }

    // MARK: Names in what is said

    private static func clues(_ check: Check) {
        func line(_ speaker: String, _ start: Double, _ text: String) -> NameClues.Line {
            .init(speaker: speaker, start: start, end: start + 3, text: text)
        }
        let common: (String) -> Bool = { ["hard", "great", "monday"].contains($0.lowercased()) }
        func suggest(_ lines: [NameClues.Line], known: [String] = ["Dana Lopez", "Chris"], taken: Set<String> = []) -> [String: NameSuggestion] {
            NameClues.suggestions(from: lines, known: known, unnamed: ["s1", "s2"], taken: taken, isEveryday: common)
        }
        let intro = suggest([line("s1", 0, "Hi, this is Dana."), line("s2", 4, "Hello.")])
        check("someone who says their name is suggested by it",
            intro["s1"]?.name == "Dana Lopez" && intro["s1"]?.reason == .introduced && intro["s2"] == nil, "\(intro)")
        let asked = suggest([
            line("me", 0, "Dana, what do you think?"), line("s2", 4, "I like it."),
            line("me", 30, "And the budget, Dana?"), line("s2", 34, "It is fine."),
        ])
        check("whoever answers to a name twice is suggested by it", asked["s2"]?.name == "Dana Lopez" && asked["s2"]?.reason == .addressed, "")
        check("one answer is not enough",
            suggest([line("me", 0, "Dana, what do you think?"), line("s2", 4, "I like it.")]).isEmpty, "")
        check("being talked about is not a name",
            suggest([line("me", 0, "Dana sent the file."), line("s2", 4, "Good."), line("s1", 8, "This is hard. This is Monday.")]).isEmpty, "")
        check("a name already given is not suggested again", suggest([line("s1", 0, "This is Dana.")], taken: ["danalopez"]).isEmpty, "")
    }

    // MARK: Storage

    private static func storage(_ model: AppModel, _ check: Check) {
        let store = model.store
        let id = UUID().uuidString
        guard (try? store.beginMeeting(id: id, micFile: id + ".mic.sjournal", systemFile: id + ".call.sjournal")) != nil else {
            return check("meeting for voices", false, "")
        }
        let (segment, times) = said(.system, 0, 6, "alpha beta gamma delta epsilon zeta", meeting: id)
        store.addSegment(segment)
        store.saveWords(times, for: segment)
        check("word times are kept", store.words(of: id)[segment.id] == times, "")

        let good = VoiceDecider.cut(segment, words: times, speakers: ["s1", "s1", "s2", "s2", "s2", "s1"])
        var bad = good
        bad[1].segment.text = "gamma delta"
        check("a split that would lose a word is refused",
            !store.splitSegments(id, [segment.id: bad]) && store.segments(of: id).map(\.text) == [segment.text], "")
        check("a split is saved", store.splitSegments(id, [segment.id: good]) && store.segments(of: id).count == 3, "")
        try? store.reload()
        check("and reads back the same words from disk",
            store.segments(of: id).map(\.text).joined(separator: " ") == segment.text
                && store.segments(of: id).map(\.speaker) == ["s1", "s2", "s1"]
                && store.words(of: id).values.map(\.count).sorted() == [1, 2, 3], "")

        // Saved by 0.2: one print per voice, nothing else.
        let before = Data(#"{"title":"Sync","autoTitle":false,"people":["Ana"],"speakerNames":{"s1":"Ana"},"voices":{"s1":[1,0,0]},"recognized":["s1"]}"#.utf8)
        let details = try? JSONDecoder().decode(Meeting.Details.self, from: before)
        var saved = Meeting(id: "old", createdAt: Date())
        saved.details = details ?? .init()
        check("meetings saved with single prints still load",
            details?.heard == nil && saved.voiceSamples("s1").first?.print == [1, 0, 0] && saved.name(for: "s1") == "Ana", "")
        if case .recognized = saved.nameSource(for: "s1") {} else { check("and still say a name was recognized", false, "") }

        // Nothing that leaves the app carries a print.
        let secret = voice(6)
        store.updateMeeting(id) {
            $0.details.heard = ["s1": HeardVoice(samples: [VoiceSample(print: secret, seconds: 20, source: .call, meetingID: id, speaker: "s1")])]
            $0.details.suggestions = ["s2": NameSuggestion(name: "Quentin", reason: .voice)]
            $0.status = .done
        }
        let markdown = model.meetings.markdown(id) ?? ""
        let packed = secret.withUnsafeBytes { Data($0) }.base64EncodedString()
        check("voice prints and guesses are never in what is shared",
            !markdown.isEmpty && !markdown.contains(packed) && !markdown.contains(packed.prefix(24)) && !markdown.contains("Quentin")
                && !markdown.lowercased().contains("print") && !markdown.contains("0.99"), "")
        try? store.db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
        let raw = (try? Data(contentsOf: Paths.database)) ?? Data()
        check("voice prints are sealed on disk",
            !raw.isEmpty && raw.range(of: secret.withUnsafeBytes { Data($0) }) == nil && raw.range(of: Data(packed.utf8)) == nil, "")

        // Forgetting.
        model.meetings.setSpeakerName(id, speaker: "s1", name: "Marisol")
        let person = store.terms.first { $0.text == "Marisol" }
        check("naming a voice teaches the person", person?.knowsVoice == true, "")
        if let person {
            store.forgetVoices(of: [person.id])
            check("a voice can be forgotten, here and in the meeting",
                store.terms.first { $0.id == person.id }?.knowsVoice == false && store.meeting(id)?.details.heard?["s1"] == nil
                    && store.meeting(id)?.name(for: "s1") == "Marisol", "")
            store.updateMeeting(id) { $0.details.heard = ["s1": HeardVoice(samples: [VoiceSample(print: secret, seconds: 20, source: .call)])] }
            store.deleteTerms([person.id])
            check("deleting a person removes their prints", store.meeting(id)?.details.heard?["s1"] == nil, "")
        }
        store.saveOwnerVoice(OwnerVoice(samples: [VoiceSample(print: secret, seconds: 9, source: .dictation)]))
        try? store.reload()
        check("the owner's voice is kept", store.ownerVoice.samples.count == 1, "")
        store.forgetOwnerVoice()
        try? store.reload()
        check("the owner's voice can be forgotten", store.ownerVoice.samples.isEmpty, "")
        store.deleteMeeting(id)
        check("deleting a meeting removes its word times", store.words(of: id).isEmpty, "")
    }

    // MARK: Corrections

    private static func corrections(_ model: AppModel, _ check: Check) {
        let store = model.store
        let meetings = model.meetings
        func meeting(_ prints: [String: [Float]], title: String = "") -> String {
            let id = UUID().uuidString
            _ = try? store.beginMeeting(id: id, micFile: id + ".mic.sjournal", systemFile: id + ".call.sjournal")
            for (index, key) in ([MeetingSegment.me] + prints.keys.sorted()).enumerated() {
                var (segment, times) = said(.system, Double(index * 10), Double(index * 10 + 6), "line number \(index) from someone", meeting: id)
                segment.speaker = key
                store.addSegment(segment)
                store.saveWords(times, for: segment)
            }
            store.updateMeeting(id) {
                $0.status = .done
                $0.details.heard = prints.reduce(into: [:]) { heard, entry in
                    heard[entry.key] = HeardVoice(samples: [
                        VoiceSample(print: entry.value, seconds: 25, source: .call, meetingID: id, speaker: entry.key)
                    ])
                }
            }
            return id
        }
        func person(_ name: String) -> VocabularyTerm? { store.terms.first { $0.text == name } }

        let earlier = meeting(["s1": voice(0, mix: 0.1), "s2": voice(2)])
        let id = meeting(["s1": voice(0), "s2": voice(1), "s3": voice(1, mix: 0.1)])
        meetings.setSpeakerName(id, speaker: "s1", name: "Noor")
        check("a given name is offered for the same voice in earlier meetings",
            meetings.earlierOffer?.places == [.init(meetingID: earlier, speaker: "s1")], "\(meetings.earlierOffer?.places.count ?? 0)")
        meetings.acceptEarlier()
        let there = store.meeting(earlier)
        check("accepting names it there as recognized, without teaching",
            there?.name(for: "s1") == "Noor" && there?.details.recognized == ["s1"] && person("Noor")?.voiceProfile.samples.count == 1, "")

        meetings.setSpeakerName(id, speaker: "s1", name: "Iris")
        check("a corrected name takes back what the wrong one taught",
            person("Noor")?.knowsVoice == false && person("Iris")?.voiceProfile.samples.count == 1, "")
        meetings.undoCorrection(id)
        check("undo puts the name and what it taught back",
            store.meeting(id)?.name(for: "s1") == "Noor" && person("Noor")?.knowsVoice == true && person("Iris") == nil, "")

        meetings.mergeVoices(id, "s3", into: "s2")
        check("two voices that are one person become one",
            !store.segments(of: id).contains { $0.speaker == "s3" } && store.segments(of: id).filter { $0.speaker == "s2" }.count == 2
                && store.meeting(id)?.details.heard?["s3"] == nil, "")
        meetings.undoCorrection(id)
        check("and can be taken apart again", store.segments(of: id).contains { $0.speaker == "s3" }, "")

        let line = store.segments(of: id).first { $0.speaker == "s2" }!
        meetings.moveLines(id, [line.id], to: nil, name: "Tomas")
        let moved = store.segments(of: id).first { $0.id == line.id }!
        check("one line can go to someone new",
            store.meeting(id)?.name(for: moved.speaker) == "Tomas" && moved.speaker == "s2" || moved.speaker == "s4", moved.speaker)
        check("moving a line never changes its words", moved.text == line.text, "")
        meetings.undoCorrection(id)
        check("a moved line can be put back", store.segments(of: id).first { $0.id == line.id }?.speaker == "s2", "")

        store.updateMeeting(id) { $0.details.suggestions = ["s2": NameSuggestion(name: "Pia", reason: .voice)] }
        check("a guess is not shown as a name", store.meeting(id)?.name(for: "s2") == "Speaker 2", "")
        meetings.rejectSuggestion(id, speaker: "s2")
        check("a guess can be turned down for good",
            store.meeting(id)?.details.suggestions?["s2"] == nil && store.meeting(id)?.details.rejected?["s2"] == ["pia"], "")
        store.updateMeeting(id) { $0.details.suggestions = ["s2": NameSuggestion(name: "Pia", reason: .voice)] }
        meetings.acceptSuggestion(id, speaker: "s2")
        check("a guess that is accepted becomes a name and teaches", store.meeting(id)?.name(for: "s2") == "Pia" && person("Pia")?.knowsVoice == true, "")

        meetings.mergeVoices(id, "s3", into: MeetingSegment.me)
        let taughtMe = store.ownerVoice.samples
        meetings.mergeVoices(id, "s2", into: MeetingSegment.me)
        check("a second voice of mine keeps what the first one taught",
            store.ownerVoice.samples.contains { $0.seconds == taughtMe.first?.seconds && VoicePrints.similarity($0.print, taughtMe.first?.print ?? []) > 0.9 }, "")
        meetings.undoCorrection(id)
        meetings.setSpeakerName(id, speaker: MeetingSegment.me, name: "Quill")
        meetings.setSpeakerName(id, speaker: MeetingSegment.me, name: "me")
        check("my own name takes a wrong one off my voice, with what it taught",
            store.meeting(id)?.name(for: MeetingSegment.me) == "Me"
                && person("Quill")?.voiceProfile.samples.contains { $0.meetingID == id && $0.speaker == MeetingSegment.me } != true, "")
        meetings.undoCorrection(id)
        meetings.undoCorrection(id)
        check("a voice can be marked as mine", !store.segments(of: id).contains { $0.speaker == "s3" } && !store.ownerVoice.samples.isEmpty, "")

        // Undo touches this correction only.
        let second = meeting(["s1": voice(4)])
        meetings.setSpeakerName(second, speaker: "s1", name: "Omar")
        let third = meeting(["s1": voice(4, mix: 0.1)])
        meetings.setSpeakerName(third, speaker: "s1", name: "Omar")
        meetings.setTitle(second, "Planning")
        meetings.undoCorrection(second)
        check("undo keeps what other meetings taught, and a title typed since",
            person("Omar")?.voiceProfile.samples.map(\.meetingID) == [third] && store.meeting(second)?.title == "Planning"
                && store.meeting(second)?.details.speakerNames["s1"] == nil, "")
        if let omar = person("Omar") { store.forgetVoices(of: [omar.id]) }
        check("a forgotten voice cannot come back through undo", meetings.corrections.isEmpty, "")

        // One name typed, corrected later; and a line that was someone else's.
        let pair = meeting([MeetingSegment.them: voice(5)])
        meetings.setPeople(pair, "Lena")
        meetings.setPeople(pair, "Lars")
        check("changing the one typed name moves the voice", person("Lena")?.knowsVoice != true && person("Lars")?.knowsVoice == true, "")
        let theirs = store.segments(of: pair).first { $0.speaker == MeetingSegment.them }!
        store.addSegment(said(.system, 60, 66, "and one more line here", meeting: pair).0)
        meetings.moveLines(pair, [theirs.id], to: nil, name: "Carl")
        check("moving one line does not rename the other person", store.meeting(pair)?.name(for: MeetingSegment.them) == "Lars", "")
        store.updateMeeting(pair) {
            $0.details.people = []
            $0.details.addedPeople = nil
            $0.details.speakerNames[MeetingSegment.them] = "Vera"
            $0.details.recognized = [MeetingSegment.them]
            $0.details.people = ["Vera"]
            $0.details.addedPeople = ["Vera"]
        }
        meetings.setSpeakerName(pair, speaker: MeetingSegment.them, name: "")
        check("a wrongly recognized name can be taken off", store.meeting(pair)?.name(for: MeetingSegment.them) == "Them", "")

        for meeting in [id, earlier, second, third, pair] { store.deleteMeeting(meeting) }
        store.deleteTerms(Set(store.terms.filter { ["Noor", "Iris", "Tomas", "Pia", "Omar", "Quill", "Lena", "Lars", "Carl"].contains($0.text) }.map(\.id)))
        store.forgetOwnerVoice()
        meetings.corrections = [:]
        meetings.earlierOffer = nil
    }

    // MARK: Telling apart again

    /// A meeting recorded before the owner's voice was known, separated again once it is.
    static func again(_ model: AppModel, check: Check) async {
        let store = model.store
        let meetings = model.meetings
        let id = UUID().uuidString
        let file = id + ".mic.sjournal"
        _ = try? store.beginMeeting(id: id, micFile: file, systemFile: id + ".call.sjournal")
        (try? AudioJournalWriter(url: Paths.meetingAudioFile(file), vault: model.vault))?.close()
        let ana = voice(0), ben = voice(1), mine = voice(3)
        let parts = [
            said(.mic, 0, 8, "I will start with the budget for next year then", meeting: id),
            said(.mic, 10, 18, "and I am a guest at the same microphone today", meeting: id),
            said(.system, 20, 28, "this is the first caller talking about the plan", meeting: id),
            said(.system, 30, 38, "and this is the second caller with a question", meeting: id),
        ]
        for (segment, words) in parts {
            store.addSegment(segment)
            store.saveWords(words, for: segment)
        }
        store.updateMeeting(id) { $0.status = .done }
        meetings.savedSource = { _, blank in
            var source = blank
            source.voices = blank.track == .mic
                ? track(40, [(0, mine, [0..<9]), (1, voice(2), [10..<19])])
                : track(40, [(0, ana, [20..<29]), (1, ben, [30..<39])])
            return source
        }
        defer { meetings.savedSource = nil }
        func speaker(_ part: Int) -> String? { store.segments(of: id).first { $0.id == parts[part].0.id }?.speaker }

        await meetings.separateAgain(id)
        check("without my voice, two people at the microphone are two people",
            speaker(0) != speaker(1) && speaker(0) != MeetingSegment.me && speaker(1) != MeetingSegment.me && speaker(2) != speaker(3), "")
        let asked = store.meeting(id)!
        check("the question names both voices at the microphone", Set(meetings.voicesToChoose(asked)) == [speaker(0) ?? "", speaker(1) ?? ""], "")
        meetings.noneIsMe(id)
        check("none of these is an answer too", meetings.voicesToChoose(store.meeting(id)!).isEmpty, "")
        meetings.undoCorrection(id)
        check("and can be undone", meetings.voicesToChoose(store.meeting(id)!).count == 2, "")
        meetings.mergeVoices(id, speaker(0) ?? "", into: MeetingSegment.me)
        check("choosing my voice names it and teaches it at once",
            speaker(0) == MeetingSegment.me && store.ownerVoice.profile != nil && meetings.voicesToChoose(store.meeting(id)!).isEmpty, "")
        meetings.undoCorrection(id)
        check("a wrong choice is taken back, with what it taught", speaker(0) != MeetingSegment.me && store.ownerVoice.samples.isEmpty, "")
        meetings.setSpeakerName(id, speaker: speaker(2) ?? "", name: "Ines")
        store.updateMeeting(id) { $0.details.suggestions = [speaker(3) ?? "": NameSuggestion(name: "Goran", reason: .voice)] }
        meetings.rejectSuggestion(id, speaker: speaker(3) ?? "")

        store.updateMeeting(id) { $0.details.done = [DoneTask(text: "send the plan", who: "Ines", at: Date(), speaker: speaker(2))] }

        store.saveOwnerVoice(OwnerVoice(samples: (0..<3).map { _ in VoiceSample(print: mine, seconds: 9, source: .dictation) }))
        await meetings.separateAgain(id)
        check("a ticked item follows its voice to the new key", store.meeting(id)?.details.done?.first?.speaker == speaker(2), "")
        let now = store.meeting(id)
        check("once it is known, the guest is someone else",
            speaker(0) == MeetingSegment.me && speaker(1) != MeetingSegment.me && now?.details.meByVoice == true, "\(speaker(1) ?? "")")
        check("names I gave are carried over, and answers too",
            now?.name(for: speaker(2) ?? "") == "Ines" && now?.details.rejected?[speaker(3) ?? ""] == ["goran"],
            "\(now?.details.speakerNames ?? [:])")
        check("telling apart again teaches a name once",
            store.terms.first { $0.text == "Ines" }?.voiceProfile.samples.count == 1, "")

        meetings.mergeVoices(id, speaker(3) ?? "", into: MeetingSegment.me)
        await meetings.separateAgain(id)
        check("a voice I marked as mine stays mine, and pulls nobody else in",
            speaker(3) == MeetingSegment.me && speaker(1) != MeetingSegment.me && speaker(2) != MeetingSegment.me, "")
        store.deleteMeeting(id)
        store.deleteTerms(Set(store.terms.filter { $0.text == "Ines" }.map(\.id)))
        store.forgetOwnerVoice()
    }

    // MARK: Screens

    /// A meeting with every kind of name in it: given, recognized, guessed and unknown.
    static func snapshots(_ model: AppModel, to folder: URL, render: (AnyView, NSSize, URL) -> Void) async {
        let store = model.store
        let id = UUID().uuidString
        _ = try? store.beginMeeting(id: id, micFile: id + ".mic.sjournal", systemFile: id + ".call.sjournal")
        model.meetings.setPeople(id, "Chris, Dana, Priya")
        let lines: [(String, Double, String)] = [
            (MeetingSegment.me, 2, "Thanks for making time. Can everyone see the latency numbers?"),
            ("s1", 9, "Yes. The first word shows up fast, but long recordings stall near the end."),
            ("s4", 18, "Same here on the older laptop, about two seconds."),
            ("s2", 26, "I can write that up. Do we want it before the release or after?"),
            (MeetingSegment.me, 34, "Before, please."),
            ("s3", 38, "Sorry, I joined late. Which build are we talking about?"),
            ("s1", 45, "The one from Friday."),
        ]
        for (speaker, start, text) in lines {
            var (segment, _) = said(speaker == "s4" || speaker == MeetingSegment.me ? .mic : .system, start, start + 6, text, meeting: id)
            segment.speaker = speaker
            store.addSegment(segment)
        }
        store.updateMeeting(id) {
            $0.status = .done
            $0.duration = 1_694
            $0.micFile = nil
            $0.systemFile = nil
            $0.details.meByVoice = true
            $0.details.speakerNames = ["s1": "Chris"]
            $0.details.recognized = ["s1"]
            $0.details.suggestions = ["s2": NameSuggestion(name: "Dana", reason: .voice)]
        }
        store.updateMeeting(id) { $0.details.unsure = store.segments(of: id).last.map { [$0.id] } }
        model.meetings.setSpeakerName(id, speaker: "s4", name: "Priya")
        model.meetings.earlierOffer = EarlierOffer(
            meetingID: id, name: "Priya", places: [.init(meetingID: "a", speaker: "s1"), .init(meetingID: "b", speaker: "s2")])
        render(
            AnyView(DashboardWindow.shared.makeRootView(tab: .meetings)), NSSize(width: 1_060, height: 1_010),
            folder.appendingPathComponent("voices.png"))
        var known = VocabularyTerm(text: "Chris", kind: .person)
        known.updateVoice { $0.add([VoiceSample(print: voice(0), seconds: 60, source: .call, meetingID: id, speaker: "s1")]) }
        store.saveTerms([known])
        render(
            AnyView(DashboardWindow.shared.makeRootView(tab: .dictionary)), NSSize(width: 940, height: 640),
            folder.appendingPathComponent("directory-voice.png"))
        render(
            AnyView(TermEditor(term: known).environmentObject(store)), NSSize(width: 480, height: 540),
            folder.appendingPathComponent("directory-entry.png"))
        store.deleteMeeting(id)
        store.deleteTerms(Set(store.terms.filter { ["Chris", "Priya"].contains($0.text) }.map(\.id)))
        model.meetings.earlierOffer = nil
        model.meetings.corrections = [:]
        render(
            AnyView(DashboardWindow.shared.makeRootView(tab: .settings)), NSSize(width: 940, height: 2_900),
            folder.appendingPathComponent("settings-all.png"))
    }
}
