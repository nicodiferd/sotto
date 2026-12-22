import SwiftUI

/// Checks for names during a call. Made-up voices, no models.
@MainActor
enum LiveTests {
    typealias Check = (String, Bool, String) -> Void

    static func run(_ model: AppModel, check: Check) async {
        journal(model, check)
        naming(check)
        answers(check)
        await behind(model, check)
        await after(model, check)
        await pretend(model, check)
    }

    // MARK: Made-up hearing

    /// What was heard after some seconds, with voices at their places.
    static func heard(
        _ track: MeetingSegment.Track, until known: Double, _ talk: [(channel: Int, print: [Float], spans: [Range<Double>])]
    ) -> LiveEar.Heard {
        var heard = LiveEar.Heard(track: track)
        heard.known = known
        heard.read = known
        heard.voices = VoiceTests.track(known, talk.map { entry in
            (entry.channel, entry.print, entry.spans.filter { $0.lowerBound < known }.map { $0.clamped(to: 0..<known) })
        })
        while heard.voices.activity.count < LiveEar.voices {
            heard.voices.activity.append([UInt8](repeating: 0, count: Int(known / VoiceTrack.frame)))
            heard.voices.prints.append([])
        }
        return heard
    }

    // MARK: The recording comes first

    private static func journal(_ model: AppModel, _ check: Check) {
        try? Paths.ensure()
        let name = UUID().uuidString + ".sjournal"
        let url = Paths.meetingAudioFile(name)
        defer { try? FileManager.default.removeItem(at: url) }
        guard let writer = try? AudioJournalWriter(url: url, vault: model.vault), let reader = try? AudioJournalReader(url: url, vault: model.vault)
        else { return check("a journal can be followed", false, "") }
        let rate = AudioJournal.sampleRate
        let audio = (0..<rate * 12).map { Float(sin(Double($0) / 20)) * 0.3 }
        var seen: [Float] = []
        for second in 0..<6 {
            try? writer.append(Array(audio[second * rate..<(second + 1) * rate]))
            if second == 2 { seen += (try? reader.next(100)) ?? [] }
        }
        check("a journal is read while it is written", seen.count == rate * 3, "\(seen.count)")
        // A chunk that is only half on disk yet.
        let whole = (try? Data(contentsOf: url)) ?? Data()
        let folder = Paths.root.appendingPathComponent("cut", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cut = folder.appendingPathComponent(name)
        try? whole.prefix(whole.count - 500).write(to: cut)
        check("a chunk still being written is left for later",
            (try? AudioJournalReader(url: cut, vault: model.vault).next(100))?.count == rate * 5, "")
        // Far behind: nothing is lost, and it comes in small helpings.
        for second in 6..<12 { try? writer.append(Array(audio[second * rate..<(second + 1) * rate])) }
        writer.close()
        let next = (try? reader.next(4)) ?? []
        seen += next
        while let more = try? reader.next(4), !more.isEmpty { seen += more }
        let all = (try? AudioJournal.read(url: url, vault: model.vault)) ?? []
        check("whoever follows late hears the same, a little at a time", next.count == rate * 4 && seen == all && all.count == rate * 12, "")
    }

    // MARK: Names

    private static func naming(_ check: Check) {
        let mine = VoiceTests.voice(3), ana = VoiceTests.voice(0), stranger = VoiceTests.voice(1)
        var known = LiveNamer.Knowledge()
        known.decider.owner = VoiceTests.profile(mine)
        known.decider.people = [.init(id: "a", name: "Ana", profile: VoiceTests.profile(ana, .call))]
        let lines = [
            VoiceTests.said(.mic, 0, 4, "good morning to both of you"), VoiceTests.said(.system, 5, 8, "morning"),
            VoiceTests.said(.system, 10, 20, "I have the numbers here with me today"), VoiceTests.said(.system, 22, 34, "and I am new so hello to everyone"),
            VoiceTests.said(.system, 36, 46, "welcome then let us begin with the numbers"),
        ]
        let times = Dictionary(uniqueKeysWithValues: lines.map { ($0.0.id, $0.1) })
        let call: [(channel: Int, print: [Float], spans: [Range<Double>])] = [(2, ana, [5..<8, 10..<20, 36..<46]), (5, stranger, [22..<34])]
        func speakers(_ view: LiveNamer.View) -> [String?] { view.segments.map { view.shown($0.speaker) } }

        var namer = LiveNamer()
        namer.add(lines.prefix(2).map(\.0))
        check("a line shows at once, before its voice is known",
            namer.view(known).segments.map(\.speaker) == [LiveNamer.pending, LiveNamer.pending], "")
        namer.hear([heard(.mic, until: 9, [(0, mine, [0..<4])]), heard(.system, until: 9, call)], words: times)
        let early = namer.view(known)
        check("three seconds name nobody but the owner", speakers(early) == ["Me", nil], "\(speakers(early))")
        namer.add(lines.map(\.0))
        namer.hear([heard(.mic, until: 50, [(0, mine, [0..<4])]), heard(.system, until: 50, call)], words: times)
        let later = namer.view(known)
        check("a known voice gets its name, also on earlier lines", speakers(later) == ["Me", "Ana", "Ana", nil, "Ana"], "\(speakers(later))")
        check("an unknown voice stays unnamed", later.names.count == 1 && later.suggestions.isEmpty && later.segments[3].speaker != later.segments[2].speaker, "")
        // The voice drifts a little: still the same name.
        namer.hear([heard(.system, until: 90, [(2, VoiceTests.voice(0, mix: 0.52), [5..<8, 10..<20, 36..<46, 50..<89]), (5, stranger, [22..<34])])], words: times)
        check("a name on the screen stays while it still fits", speakers(namer.view(known)) == ["Me", "Ana", "Ana", nil, "Ana"], "")

        // A first idea before the voices are settled.
        let fresh = VoiceTests.said(.system, 92, 97, "one more thing before we go")
        namer.add([fresh.0])
        namer.hint(fresh.0.id, sounds: [stranger, ana], tuning: known.decider.tuning)
        check("a line with two voices is not guessed", namer.view(known).segments.last?.speaker == LiveNamer.pending, "")
        namer.hint(fresh.0.id, sounds: [stranger, stranger], tuning: known.decider.tuning)
        check("a line that clearly sounds like one voice is", namer.view(known).segments.last?.speaker == later.segments[3].speaker, "")

        // Callers heard through the loudspeakers stay two people.
        var loud = LiveNamer()
        loud.add(lines.map(\.0))
        let muddy = VoicePrints.normalized(zip(ana, stranger).map { $0 + $1 })
        loud.hear([
            heard(.mic, until: 50, [(0, mine, [0..<4]), (1, muddy, [10.1..<20.1, 22.1..<34.1])]), heard(.system, until: 50, call),
        ], words: times)
        let two = loud.view(known)
        check("two callers are not joined by their echo", two.segments[2].speaker != two.segments[3].speaker, "")
    }

    private static func answers(_ check: Check) {
        let mine = VoiceTests.voice(3), guest = VoiceTests.voice(1), ana = VoiceTests.voice(0)
        var known = LiveNamer.Knowledge()
        known.decider.people = [.init(id: "a", name: "Ana", profile: VoiceTests.profile(ana, .call))]
        let lines = [
            VoiceTests.said(.mic, 0, 12, "I think we should start with the plan"), VoiceTests.said(.mic, 14, 26, "and I would rather hear the numbers first"),
            VoiceTests.said(.system, 28, 40, "either way is fine with me really"),
        ]
        let times = Dictionary(uniqueKeysWithValues: lines.map { ($0.0.id, $0.1) })
        var namer = LiveNamer()
        namer.add(lines.map(\.0))
        let mic: [(channel: Int, print: [Float], spans: [Range<Double>])] = [(0, mine, [0..<12]), (1, guest, [14..<26, 42..<60])]
        namer.hear([heard(.mic, until: 27, mic)], words: times)
        let open = namer.view(known)
        check("two voices at the microphone and no known owner: a question",
            open.askMe.count == 2 && !open.segments.contains { $0.speaker == MeetingSegment.me }, "\(open.askMe)")
        namer.hear([heard(.mic, until: 41, mic), heard(.system, until: 41, [(0, ana, [28..<40])])], words: times)
        known.answers = [LiveNamer.Voice(.mic, 0): .me, LiveNamer.Voice(.system, 0): .name("Dana")]
        let told = namer.view(known)
        check("my answer names my voice", told.segments[0].speaker == MeetingSegment.me && told.askMe.isEmpty, "")
        check("a name I give is never replaced by a recognized one", told.shown(told.segments[2].speaker) == "Dana" && told.given.contains(told.segments[2].speaker), "")
        known.answers[LiveNamer.Voice(.mic, 1)] = .name("Gil")
        let more = VoiceTests.said(.mic, 44, 58, "as I said before it is all there")
        namer.add([more.0])
        namer.hear([heard(.mic, until: 61, mic)], words: [more.0.id: more.1])
        let both = namer.view(known)
        check("a name goes to earlier and later lines", both.segments.filter { both.shown($0.speaker) == "Gil" }.count == 2, "")
        check("where a named voice talked is remembered",
            namer.spots(of: [LiveNamer.Voice(.mic, 1)]).map(\.start) == [14, 44], "")
        check("how far the lines are settled is known for each recording", namer.settledUntil == [0: 58, 1: 40], "\(namer.settledUntil)")
        known.answers = [:]
        known.noneIsMe = true
        check("none of these is me is an answer too", namer.view(known).askMe.isEmpty, "")
    }

    // MARK: Falling behind

    private static func behind(_ model: AppModel, _ check: Check) async {
        let store = model.store
        let id = UUID().uuidString
        let file = id + ".mic.sjournal"
        guard (try? store.beginMeeting(id: id, micFile: file, systemFile: id + ".call.sjournal")) != nil,
            let writer = try? AudioJournalWriter(url: Paths.meetingAudioFile(file), vault: model.vault)
        else { return check("meeting for live names", false, "") }
        let (line, times) = VoiceTests.said(.mic, 0, 5, "the recording goes on without the names", meeting: id)
        store.addSegment(line)
        store.saveWords(times, for: line)
        let session = model.meetings.makeLiveSession(id)
        for _ in 0..<30 { try? writer.append([Float](repeating: 0.1, count: AudioJournal.sampleRate)) }
        // Nobody listened, as when a dictation or a slow Mac came first.
        await session.refresh(recorded: 30)
        writer.close()
        check("live names that fall behind say so, and the lines still show",
            session.view.behind == 30 && session.view.segments.map(\.text) == [line.text], "")
        let saved = (try? AudioJournal.read(url: Paths.meetingAudioFile(file), vault: model.vault))?.count
        check("falling behind costs no audio and no words",
            saved == 30 * AudioJournal.sampleRate && store.segments(of: id) == [line], "\(saved ?? 0)")
        model.meetings.endedSessions[id] = session
        let left = await model.meetings.finishLiveNames(id)
        check("without live work, the pass after the call listens itself", left == nil && model.meetings.endedSessions.isEmpty, "")
        store.deleteMeeting(id)
    }

    // MARK: The practice meeting

    private static func pretend(_ model: AppModel, _ check: Check) async {
        let store = model.store
        let id = UUID().uuidString
        guard (try? store.beginMeeting(id: id, micFile: "none", systemFile: "none")) != nil else { return check("practice meeting", false, "") }
        let priya = PracticeMeeting.priya
        store.saveTerms([priya])
        let session = model.meetings.makeLiveSession(id)
        session.pretend = PracticeMeeting.heard
        var waiting = PracticeMeeting.lines
        func play(to time: Double) async -> (names: [String?], view: LiveNamer.View) {
            while let line = waiting.first, line[line.count - 1].end < time {
                let (segment, words) = PracticeMeeting.said(waiting.removeFirst(), meeting: id)
                store.addSegment(segment)
                store.saveWords(words, for: segment)
            }
            _ = try? await session.advance(recorded: time)
            return (session.view.segments.map { session.view.shown($0.speaker) }, session.view)
        }
        let early = await play(to: 26)
        check("practice meeting: asks whose voice is the user's, and names nobody too soon",
            early.view.askMe.count == 2 && early.names.allSatisfy { $0 == nil }, "\(early.names)")
        let late = await play(to: 60)
        check("practice meeting: a name arrives late, on the first words too",
            late.view.segments.filter { late.view.shown($0.speaker) == "Priya" }.map(\.start) == [17, 37], "\(late.names)")
        if let mine = late.view.askMe.first { session.answer(late.view.voices[mine] ?? [], .me) }
        let end = await play(to: 100)
        let strangers = end.view.segments.filter { end.view.shown($0.speaker) == nil }
        check("practice meeting: the answer holds, a line with two voices is cut, and strangers stay unnamed",
            end.view.askMe.isEmpty && end.names.filter { $0 == "Me" }.count == 3 && end.names.filter { $0 == "Priya" }.count == 3
                && Set(strangers.map(\.speaker)).count == 2, "\(end.names)")
        let after = await session.finish()
        check("practice meeting: the pass after it hears the same voices", after?[.mic]?.count == LiveEar.voices && after?[.system] != nil, "")
        store.deleteMeeting(id)

        // The same through the buttons: start, answer, stop, and the pass after it.
        let meetings = model.meetings
        func wait(_ done: () -> Bool) async {
            for _ in 0..<150 where !done() { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        meetings.startPretend(at: 100)
        guard let running = meetings.activeID else { return check("practice meeting starts", false, "") }
        await wait { store.segments(of: running).count == PracticeMeeting.lines.count && meetings.liveView?.names.values.contains("Priya") == true
            && meetings.liveView?.segments.contains { $0.speaker == LiveNamer.pending } == false }
        if let view = meetings.liveView, let mine = view.askMe.first { meetings.liveIsMe(view.voices[mine] ?? []) }
        meetings.stop()
        await wait { store.meeting(running)?.status == .done && meetings.working[running] == nil }
        let done = store.meeting(running)
        let names = store.segments(of: running).map { done?.name(for: $0.speaker) ?? "" }
        check("practice meeting: stops and is saved with the names from the call",
            !meetings.isRecording && done?.status == .done && names.filter { $0 == "Me" }.count == 3 && names.filter { $0 == "Priya" }.count == 3, "\(names)")
        store.deleteMeeting(running)
        store.deleteTerms(Set(store.terms.filter { $0.text == "Priya" }.map(\.id)))

        // The finished one with a stretch that failed.
        let retention = model.settings.meetingAudioRetention
        model.settings.meetingAudioRetention = .forever
        let speech = model.models.speech
        model.models.speech = .ready
        PracticeMeeting.addShed(to: model)
        let shed = PracticeMeeting.shedID
        func who(_ start: Double) -> String { store.segments(of: shed).first { abs($0.start - start) < 0.1 }.map { store.meeting(shed)?.name(for: $0.speaker) ?? "" } ?? "none" }
        await meetings.transcribeMissed(shed)
        check("practice meeting: the first Try Again fails and keeps the recording",
            who(35) == "none" && store.meeting(shed)?.details.missed?.count == 1 && store.meeting(shed)?.error != nil, who(35))
        await meetings.transcribeMissed(shed)
        check("practice meeting: the second one brings the line, under its voice",
            who(35) == "Bram" && store.meeting(shed)?.details.missed == nil && store.meeting(shed)?.error == nil, who(35))
        await wait { meetings.working[shed] == nil }
        check("practice meeting: and can be told apart again", store.meeting(shed).map(meetings.canSeparateAgain) == true, "")
        await meetings.separateAgain(shed)
        check("practice meeting: telling apart again keeps the names and both guesses",
            [who(0), who(10), who(23), who(57)] == ["Me", "Ilse", "Bram", "Ilse"] && store.meeting(shed)?.details.unsure?.count == 2,
            "\([who(0), who(10), who(21), who(23), who(57)]), \(store.meeting(shed)?.details.unsure?.count ?? 0)")
        store.deleteMeeting(shed)
        meetings.savedSource = nil
        meetings.savedTranscript = nil
        model.settings.meetingAudioRetention = retention
        model.models.speech = speech
        store.forgetOwnerVoice()
        meetings.corrections = [:]
        meetings.earlierOffer = nil
    }

    // MARK: After the call

    /// What the user said during the call has to survive the pass after it,
    /// and a crash in between.
    private static func after(_ model: AppModel, _ check: Check) async {
        let store = model.store
        let meetings = model.meetings
        let ana = VoiceTests.voice(0), ben = VoiceTests.voice(1), mine = VoiceTests.voice(3)
        var known = VocabularyTerm(text: "Ana", kind: .person)
        known.updateVoice { $0.add([VoiceSample(print: ana, seconds: 60, source: .call)]) }
        store.saveTerms([known])
        func meeting(_ names: [Meeting.LiveName]) -> String {
            let id = UUID().uuidString
            _ = try? store.beginMeeting(id: id, micFile: id + ".mic.sjournal", systemFile: id + ".call.sjournal")
            for (segment, times) in [
                VoiceTests.said(.mic, 0, 10, "let us go through the list from the top", meeting: id),
                VoiceTests.said(.mic, 12, 22, "I brought the printed version for all of us", meeting: id),
                VoiceTests.said(.system, 24, 34, "please send it to me as well when you can", meeting: id),
                VoiceTests.said(.system, 40, 50, "and to me since I am on the train", meeting: id),
            ] {
                store.addSegment(segment)
                store.saveWords(times, for: segment)
            }
            store.updateMeeting(id) { $0.details.liveNames = names }
            return id
        }
        meetings.savedSource = { _, blank in
            var source = blank
            source.voices = blank.track == .mic
                ? VoiceTests.track(60, [(0, mine, [0..<11]), (1, VoiceTests.voice(2), [12..<23])])
                : VoiceTests.track(60, [(0, ana, [24..<35]), (1, ben, [40..<51])])
            return source
        }
        defer { meetings.savedSource = nil }
        let names: [Meeting.LiveName] = [
            .init(name: "", isMe: true, spots: [.init(track: 0, start: 0, end: 10)]),
            .init(name: "Dana", isMe: false, spots: [.init(track: 1, start: 24, end: 34)]),
        ]
        let id = meeting(names)
        // As after a crash: the meeting is still marked as recording, only the saved answers are left.
        await meetings.recoverUnfinished()
        let done = store.meeting(id)
        func shown(_ start: Double) -> String { store.segments(of: id).first { $0.start == start }.map { done?.name(for: $0.speaker) ?? "" } ?? "" }
        check("a name typed during the call beats a recognized voice, also after a crash",
            shown(24) == "Dana" && done?.details.recognized?.isEmpty != false, "\(shown(24))")
        check("my voice from the call is mine after it, and taught",
            shown(0) == "Me" && shown(12) != "Me" && store.ownerVoice.profile != nil && done?.details.askMe == nil, "\(shown(0)), \(shown(12))")
        check("a voice nobody named stays unnamed", shown(40).hasPrefix("Speaker"), shown(40))
        check("the answers are used once", done?.status == .done && done?.details.liveNames == nil, "")

        // The pass after the call hears one voice where the user named two people.
        meetings.savedSource = { _, blank in
            var source = blank
            source.voices = blank.track == .mic ? VoiceTests.track(60, [(0, mine, [0..<23])]) : VoiceTests.track(60, [(0, ben, [24..<51])])
            return source
        }
        let merged = meeting([
            .init(name: "Dana", isMe: false, spots: [.init(track: 1, start: 24, end: 34)]),
            .init(name: "Gil", isMe: false, spots: [.init(track: 1, start: 40, end: 50)]),
        ])
        await meetings.recoverUnfinished()
        let both = store.meeting(merged)
        let labels = store.segments(of: merged).filter { $0.track == .system }.map { both?.name(for: $0.speaker) ?? "" }
        check("two names the user gave stay two people", labels == ["Dana", "Gil"], "\(labels)")

        // One main voice at the microphone counted as me, but the user picked the quiet one.
        store.forgetOwnerVoice()
        meetings.savedSource = { _, blank in
            var source = blank
            source.voices = blank.track == .mic
                ? VoiceTests.track(400, [(0, mine, [0..<11]), (1, VoiceTests.voice(2), [12..<23, 60..<390])])
                : VoiceTests.track(60, [(0, ana, [24..<35]), (1, ben, [40..<51])])
            return source
        }
        let quiet = meeting([.init(name: "", isMe: true, spots: [.init(track: 0, start: 0, end: 10)])])
        let (long, longTimes) = VoiceTests.said(.mic, 60, 390, Array(repeating: "the guest goes on and on about this", count: 30).joined(separator: " "), meeting: quiet)
        store.addSegment(long)
        store.saveWords(longTimes, for: long)
        await meetings.recoverUnfinished()
        let lines = store.segments(of: quiet)
        check("picking my own quiet voice does not make the guest me too",
            lines.first { $0.start == 0 }?.speaker == MeetingSegment.me && lines.last?.speaker != MeetingSegment.me, "\(lines.map(\.speaker))")
        check("and only my voice is taught",
            store.ownerVoice.samples.count == 1 && VoicePrints.similarity(store.ownerVoice.samples[0].print, mine) > 0.99, "")

        // A line the user claimed stays theirs when the rest of "me" turns out to be someone else.
        let claimed = meeting([])
        store.updateMeeting(claimed) { $0.status = .done }
        let firsts = store.segments(of: claimed).filter { $0.track == .mic }
        store.relabelSegments(claimed, [firsts[1].id: ("s7", false)])
        store.updateMeeting(claimed) {
            $0.details.heard = [
                MeetingSegment.me: HeardVoice(samples: [VoiceSample(print: ana, seconds: 40, source: .microphone)]),
                "s7": HeardVoice(samples: [VoiceSample(print: mine, seconds: 20, source: .microphone)]),
            ]
        }
        var small = VoiceTests.said(.mic, 52, 54, "yes please", meeting: claimed).0
        small.speaker = "s8"
        store.addSegment(small)
        meetings.moveLines(claimed, [small.id], to: nil, name: "me")
        meetings.mergeVoices(claimed, "s7", into: MeetingSegment.me)
        let settled = store.segments(of: claimed)
        check("my own lines stay mine when somebody else stops being me",
            settled.first { $0.id == small.id }?.speaker == MeetingSegment.me && settled.first { $0.id == firsts[0].id }?.speaker != MeetingSegment.me
                && settled.first { $0.id == firsts[1].id }?.speaker == MeetingSegment.me, "\(settled.map(\.speaker))")
        store.deleteMeeting(claimed)

        // "None of these is me", said during the call, holds after it.
        store.forgetOwnerVoice()
        let none = meeting([])
        store.updateMeeting(none) { $0.details.noneIsMe = true }
        await meetings.recoverUnfinished()
        check("none of these is me holds after the call",
            store.meeting(none).map { meetings.voicesToChoose($0).isEmpty } == true && !store.segments(of: none).contains { $0.speaker == MeetingSegment.me }, "")

        // The user's Ana is one voice, Sotto's Ana another.
        meetings.savedSource = { _, blank in
            var source = blank
            source.voices = blank.track == .mic ? VoiceTests.track(60, [(0, mine, [0..<23])]) : VoiceTests.track(60, [(0, ana, [24..<35]), (1, ben, [40..<51])])
            return source
        }
        let twins = meeting([.init(name: "Ana", isMe: false, spots: [.init(track: 1, start: 40, end: 50)])])
        await meetings.recoverUnfinished()
        let two = store.meeting(twins)
        func who(_ start: Double) -> String { store.segments(of: twins).first { $0.start == start }.map { two?.name(for: $0.speaker) ?? "" } ?? "" }
        check("a name the user gave is taken off the voice Sotto had put it on", who(40) == "Ana" && who(24) != "Ana", "\(who(24)), \(who(40))")

        // A wrong guess corrected: the people the user typed stay.
        meetings.setPeople(twins, "Ana, Bob")
        store.updateMeeting(twins) { $0.details.recognized = store.segments(of: twins).first { $0.start == 40 }.map { [$0.speaker] } }
        meetings.setSpeakerName(twins, speaker: store.segments(of: twins).first { $0.start == 40 }?.speaker ?? "", name: "Carl")
        check("correcting a guess keeps the people I typed", store.meeting(twins)?.details.people == ["Ana", "Bob", "Carl"], "\(store.meeting(twins)?.details.people ?? [])")

        for meeting in [id, merged, quiet, none, twins] { store.deleteMeeting(meeting) }
        store.deleteTerms(Set(store.terms.filter { ["Ana", "Dana", "Gil", "Carl"].contains($0.text) }.map(\.id)))
        store.forgetOwnerVoice()
        meetings.corrections = [:]
        meetings.earlierOffer = nil
    }

    // MARK: Screens

    static func snapshots(_ model: AppModel, to folder: URL) async {
        let store = model.store
        let id = UUID().uuidString
        _ = try? store.beginMeeting(id: id, micFile: id + ".mic.sjournal", systemFile: id + ".call.sjournal")
        model.meetings.setPeople(id, "Chris, Dana")
        let lines: [(String, MeetingSegment.Track, Double, String)] = [
            (MeetingSegment.me, .mic, 2, "Thanks for making time. Can everyone see the latency numbers?"),
            ("s2", .system, 9, "Yes. The first word shows up fast, but long recordings stall near the end."),
            ("s3", .system, 18, "Same here on the older laptop, about two seconds."),
            ("s2", .system, 26, "Then it is the cleanup pass. I can write that up."),
            ("s4", .system, 34, "Sorry, I joined late. Which build are we talking about?"),
            (LiveNamer.pending, .system, 41, "The one from Friday."),
        ]
        var view = LiveNamer.View()
        view.segments = lines.map { speaker, track, start, text in
            MeetingSegment(id: UUID().uuidString, meetingID: id, track: track, speaker: speaker, start: start, end: start + 6, text: text)
        }
        view.names = ["s2": "Chris"]
        view.suggestions = ["s3": "Dana"]
        model.meetings.showLive(id, view)
        guard let meeting = store.meeting(id) else { return }
        func shot(_ name: String, _ size: NSSize) {
            for dark in [false, true] {
                let screen = LiveMeeting(meeting: meeting)
                    .environmentObject(store).environmentObject(model.meetings).environmentObject(model.settings)
                    .environmentObject(model.models).environmentObject(DashboardNavigation())
                SelfTest.render(AnyView(screen), size: size, to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"), dark: dark)
            }
        }
        shot("live", NSSize(width: 640, height: 720))
        view.names = [:]
        view.suggestions = [:]
        view.segments = [
            ("s1", .mic, 2.0, "Let me share the printed version first, then we go through it together."), ("s2", .mic, 10, "I have a copy here as well."),
            ("s3", .system, 16, "Please send me one when you get the chance."), ("s2", .mic, 22, "On page two there is the part about the schedule."),
        ].map { speaker, track, start, text in
            MeetingSegment(id: UUID().uuidString, meetingID: id, track: track as MeetingSegment.Track, speaker: speaker, start: start, end: start + 6, text: text)
        }
        view.askMe = ["s1", "s2"]
        model.meetings.showLive(id, view)
        shot("live-question", NSSize(width: 640, height: 720))
        view.voices = ["s3": [LiveNamer.Voice(.system, 0)]]
        model.meetings.showLive(id, view)
        guard let turn = Meeting.turns(view.segments).first(where: { $0.speaker == "s3" }),
            let naming = LiveNaming(turn, in: model.meetings.shown(meeting), usual: [])
        else { return }
        for dark in [false, true] {
            let form = LiveNameForm(naming: naming).environmentObject(model.meetings)
            SelfTest.render(AnyView(form), size: NSSize(width: 480, height: 230), to: folder.appendingPathComponent("live-naming-\(dark ? "dark" : "light").png"), dark: dark)
            SelfTest.render(
                AnyView(ReadAloudSheet().environmentObject(model)), size: NSSize(width: 520, height: 430),
                to: folder.appendingPathComponent("read-aloud-\(dark ? "dark" : "light").png"), dark: dark)
        }
        model.meetings.showLive(nil, nil)

        // The same question after the call.
        for segment in view.segments {
            store.addSegment(segment)
        }
        store.updateMeeting(id) {
            $0.status = .done
            $0.duration = 1_200
            $0.micFile = nil
            $0.systemFile = nil
            $0.details.askMe = ["s1", "s2"]
            $0.details.likelyMe = "s1"
        }
        for dark in [false, true] {
            guard let done = store.meeting(id) else { break }
            let card = VoicesCard(meeting: done).padding(20)
                .environmentObject(store).environmentObject(model.meetings).environmentObject(model.settings).environmentObject(DashboardNavigation())
            SelfTest.render(AnyView(card), size: NSSize(width: 640, height: 560), to: folder.appendingPathComponent("which-voice-\(dark ? "dark" : "light").png"), dark: dark)
        }
        store.deleteMeeting(id)
    }
}
