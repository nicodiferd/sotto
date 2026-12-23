import SwiftUI

/// Checks that a name stays with the person it was given to, that a wrong one
/// can be taken back, and that a guess stays a guess. Made-up voices, no models.
@MainActor
enum NameTests {
    typealias Check = (String, Bool, String) -> Void
    typealias Line = (speaker: String, track: MeetingSegment.Track, start: Double, end: Double, text: String)
    typealias Talk = [(voice: Int, print: [Float], spans: [Range<Double>])]

    static func run(_ model: AppModel, check: Check) async {
        let bench = Bench(model)
        earlier(bench, check)
        forgetting(bench, check)
        correcting(bench, check)
        me(bench, check)
        directory(bench, check)
        saved(bench, check)
        await live(bench, check)
        await again(bench, check)
        await doubtful(bench, model, check)
        await together(bench, model, check)
        bench.finish()
    }

    /// Makes meetings and cleans up after them.
    @MainActor
    final class Bench {
        let store: Store
        let meetings: MeetingController
        let settings: AppSettings
        private let vault: Vault
        private let known: Set<String>
        private var made: [String] = []

        init(_ model: AppModel) {
            (store, meetings, settings, vault) = (model.store, model.meetings, model.settings, model.vault)
            known = Set(model.store.terms.map(\.id))
        }

        /// A finished meeting. Every voice in `sounds` was heard for 25 seconds.
        func meeting(_ lines: [Line], _ sounds: [String: [Float]] = [:], done: Bool = true) -> String {
            let id = UUID().uuidString
            let file = id + ".call.sjournal"
            _ = try? store.beginMeeting(id: id, micFile: id + ".mic.sjournal", systemFile: file)
            (try? AudioJournalWriter(url: Paths.meetingAudioFile(file), vault: vault))?.close()
            made.append(id)
            for line in lines {
                var (segment, times) = VoiceTests.said(line.track, line.start, line.end, line.text, meeting: id)
                segment.speaker = line.speaker
                store.addSegment(segment)
                store.saveWords(times, for: segment)
            }
            store.updateMeeting(id) {
                if done { $0.status = .done }
                if !sounds.isEmpty {
                    $0.details.heard = sounds.reduce(into: [:]) { heard, entry in
                        heard[entry.key] = HeardVoice(samples: [
                            VoiceSample(print: entry.value, seconds: 25, source: .call, meetingID: id, speaker: entry.key)
                        ])
                    }
                }
            }
            return id
        }

        /// One line per voice, ten seconds apart.
        func meeting(_ sounds: [String: [Float]]) -> String {
            meeting(sounds.keys.sorted().enumerated().map { index, key in
                (key, .system, Double(index * 10), Double(index * 10 + 8), "line number \(index) of this short meeting")
            }, sounds)
        }

        /// What the voice models would hear in the recordings.
        func hear(mic: Talk = [], call: Talk = [], seconds: Double = 60) {
            meetings.savedSource = { _, blank in
                var source = blank
                source.voices = VoiceTests.track(seconds, blank.track == .mic ? mic : call)
                return source
            }
        }

        func person(_ name: String) -> VocabularyTerm? { store.terms.first { $0.text == name && $0.kind == .person } }
        func teach(_ name: String, _ print: [Float]) {
            var term = VocabularyTerm(text: name, kind: .person)
            term.updateVoice { $0.add([VoiceSample(print: print, seconds: 60, source: .call)]) }
            store.saveTerms([term])
        }
        func details(_ id: String) -> Meeting.Details { store.meeting(id)?.details ?? .init() }
        func speaker(_ id: String, _ start: Double) -> String { store.segments(of: id).first { $0.start == start }?.speaker ?? "" }
        func name(_ id: String, _ start: Double) -> String { store.meeting(id)?.name(for: speaker(id, start)) ?? "" }
        func source(_ id: String, _ speaker: String) -> String {
            switch store.meeting(id)?.nameSource(for: speaker) {
            case .given: return "given"
            case .recognized: return "recognized"
            case .suggested(let guess): return "maybe " + guess.name
            default: return "unknown"
            }
        }

        /// Empties the table between two groups of checks.
        func finish() {
            for id in made { store.deleteMeeting(id) }
            made = []
            store.deleteTerms(Set(store.terms.map(\.id)).subtracting(known))
            store.forgetOwnerVoice()
            meetings.corrections = [:]
            meetings.earlierOffer = nil
            meetings.savedSource = nil
        }
    }

    private static let ana = VoiceTests.voice(0), ben = VoiceTests.voice(1), cho = VoiceTests.voice(2), mine = VoiceTests.voice(3)

    // MARK: Earlier meetings

    private static func earlier(_ bench: Bench, _ check: Check) {
        defer { bench.finish() }
        let (store, meetings) = (bench.store, bench.meetings)
        let folder = Paths.root.appendingPathComponent("vault", isDirectory: true)
        let before = bench.settings.meetingExportFolderPath
        bench.settings.meetingExportFolderPath = folder.path
        defer {
            bench.settings.meetingExportFolderPath = before
            try? FileManager.default.removeItem(at: folder)
        }
        let old = bench.meeting(["s1": VoiceTests.voice(0, mix: 0.1), "s2": cho])
        // Another day, so the two meetings never share a file name.
        store.updateMeeting(old) { $0.createdAt = Date().addingTimeInterval(-5 * 86_400) }
        guard let file = meetings.exportMarkdown(old) else { return check("a Markdown copy is written", false, "") }
        try? "my own additions".write(to: file, atomically: true, encoding: .utf8)
        /// What the folder holds of the day of the earlier meeting.
        func files() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.prefix(10) == file.lastPathComponent.prefix(10) }.map {
                (try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)) ?? ""
            }
        }
        func untouched() -> Bool { files() == ["my own additions"] }
        let id = bench.meeting(["s1": ana])
        meetings.setSpeakerName(id, speaker: "s1", name: "Jon")
        meetings.acceptEarlier()
        check("a name added to an earlier meeting leaves its files alone", bench.name(old, 0) == "Jon" && untouched(), "\(files().count)")

        meetings.setSpeakerName(id, speaker: "s1", name: "John")
        check("a corrected name is offered where the wrong one was put", meetings.earlierOffer?.places == [.init(meetingID: old, speaker: "s1")], "")
        meetings.acceptEarlier()
        check("and replaces it there, still as recognized",
            bench.name(old, 0) == "John" && bench.source(old, "s1") == "recognized" && bench.details(old).people == ["John"], "\(bench.details(old).people)")
        meetings.undoCorrection(old)
        check("undoing it there leaves the files alone too", bench.name(old, 0) == "Jon" && untouched(), "\(files().count)")

        // The name goes, and with it the offer.
        let fresh = bench.meeting(["s1": VoiceTests.voice(2, mix: 0.1)])
        meetings.setSpeakerName(fresh, speaker: "s1", name: "Ned")
        let offered = meetings.earlierOffer != nil
        meetings.setSpeakerName(fresh, speaker: "s1", name: "")
        check("an offer ends with the name it was for", offered && meetings.earlierOffer == nil, "")

        // The earlier one may really have been Jon: his own profile has a say.
        meetings.setSpeakerName(id, speaker: "s1", name: "Jon")
        bench.teach("Kim", VoiceTests.voice(0, mix: 0.1))
        store.updateMeeting(old) { $0.details.speakerNames = ["s1": "Kim"]; $0.details.recognized = ["s1"] }
        store.updateMeeting(id) { $0.details.speakerNames = ["s1": "Kim"] }
        meetings.setSpeakerName(id, speaker: "s1", name: "Lou")
        check("somebody known by their own voice keeps their name in earlier meetings", meetings.earlierOffer == nil, "")
    }

    // MARK: Forgetting

    private static func forgetting(_ bench: Bench, _ check: Check) {
        defer { bench.finish() }
        let (store, meetings) = (bench.store, bench.meetings)
        bench.teach("Priya", ana)
        let id = bench.meeting(["s1": VoiceTests.voice(0, mix: 0.5), "s2": ben, "s3": mine])
        store.updateMeeting(id) {
            $0.details.suggestions = ["s1": NameSuggestion(name: "Priya", reason: .voice), "s2": NameSuggestion(name: "Ben", reason: .voice)]
            $0.details.askMe = ["s3"]
            $0.details.likelyMe = "s3"
        }
        store.forgetVoices(of: Set([bench.person("Priya")?.id ?? ""]))
        check("a voice that was only maybe theirs is forgotten too",
            bench.details(id).heard?["s1"] == nil && bench.details(id).suggestions?["s1"] == nil, "")
        check("and nobody else's", bench.details(id).heard?["s2"] != nil && bench.details(id).suggestions?["s2"]?.name == "Ben", "")
        store.forgetOwnerVoice()
        check("the voice that was likely mine is forgotten with mine", bench.details(id).heard?["s3"] == nil && bench.details(id).likelyMe == nil, "")

        // Deleted while the voices of a meeting were being told apart.
        bench.teach("Sana", ana)
        store.saveOwnerVoice(OwnerVoice(samples: (0..<3).map { _ in VoiceSample(print: mine, seconds: 9, source: .dictation) }))
        let running = bench.meeting([(MeetingSegment.them, .system, 0, 8, "somebody says a few words"), (MeetingSegment.me, .mic, 10, 18, "and so do I today")])
        var outcome = VoiceDecider.Outcome()
        for line in store.segments(of: running) { outcome.labels[line.id] = (line.speaker, false) }
        outcome.heard = [
            MeetingSegment.them: HeardVoice(samples: [VoiceSample(print: ana, seconds: 20, source: .call)]),
            MeetingSegment.me: HeardVoice(samples: [VoiceSample(print: mine, seconds: 20, source: .microphone)]),
        ]
        outcome.names = [MeetingSegment.them: "Sana"]
        outcome.meByVoice = true
        store.deleteTerms([bench.person("Sana")?.id ?? ""])
        store.forgetOwnerVoice()
        meetings.apply(outcome, to: running)
        check("someone deleted while voices are told apart leaves no print",
            store.meeting(running)?.voiceKeys.isEmpty == true && bench.person("Sana") == nil, "\(store.meeting(running)?.voiceKeys ?? [])")
    }

    // MARK: Corrections

    private static func correcting(_ bench: Bench, _ check: Check) {
        defer { bench.finish() }
        let (store, meetings) = (bench.store, bench.meetings)

        // A line given to somebody new by mistake, in a call with one typed name.
        let call = bench.meeting(
            [(MeetingSegment.them, .system, 0, 8, "the first line of the call"), (MeetingSegment.them, .system, 100, 108, "and the second one")],
            [MeetingSegment.them: ana])
        meetings.setPeople(call, "Dana")
        let line = store.segments(of: call)[1].id
        meetings.moveLines(call, [line], to: nil, name: "Carl")
        meetings.setSpeakerName(call, speaker: bench.speaker(call, 100), name: "Dana")
        check("saying it was Dana after all leaves Dana her name",
            bench.name(call, 0) == "Dana" && bench.name(call, 100) == "Dana" && bench.person("Dana")?.knowsVoice == true && bench.person("Carl")?.knowsVoice != true,
            "\(bench.name(call, 0)), \(bench.name(call, 100))")
        check("and the wrong name leaves the meeting", bench.details(call).people == ["Dana"], "\(bench.details(call).people)")
        let other = bench.meeting([MeetingSegment.them: ana, "s1": ben])
        store.updateMeeting(other) { $0.details.people = ["Dana"] }
        meetings.mergeVoices(other, MeetingSegment.them, into: "s1")
        check("the typed name goes along into a voice without one", bench.name(other, 0) == "Dana", bench.name(other, 0))

        // "Mira" is how Mara is misheard, and also somebody's name.
        store.saveTerms([VocabularyTerm(text: "Mara", aliases: ["Mira"], kind: .person)])
        let alike = bench.meeting(["s1": ana, "s2": ben])
        meetings.setSpeakerName(alike, speaker: "s1", name: "Mara")
        meetings.setSpeakerName(alike, speaker: "s2", name: "Mira")
        check("a misheard spelling does not join two people",
            bench.name(alike, 0) == "Mara" && bench.name(alike, 10) == "Mira" && bench.details(alike).people == ["Mara", "Mira"], "\(bench.details(alike).people)")

        // Names that were corrected.
        let typo = bench.meeting(["s1": cho])
        meetings.setSpeakerName(typo, speaker: "s1", name: "Dnaa")
        meetings.setSpeakerName(typo, speaker: "s1", name: "Dana")
        check("a corrected name leaves the title and the people", store.meeting(typo)?.title == "Meeting with Dana" && bench.details(typo).people == ["Dana"], "\(bench.details(typo).people)")
        meetings.undoCorrection(typo)
        check("and comes back with undo", store.meeting(typo)?.title == "Meeting with Dnaa", store.meeting(typo)?.title ?? "")

        func guessed() -> String {
            let id = bench.meeting(["s1": ana, "s2": ben])
            store.updateMeeting(id) {
                $0.details.speakerNames = ["s1": "Marek"]
                $0.details.recognized = ["s1"]
                $0.details.people = ["Marek"]
                $0.details.addedPeople = ["Marek"]
                $0.details.title = "Meeting with Marek"
            }
            return id
        }
        let wrong = guessed()
        meetings.mergeVoices(wrong, "s1", into: MeetingSegment.me)
        check("somebody who turns out to be me leaves the people", bench.details(wrong).people.isEmpty, "\(bench.details(wrong).people)")
        let joined = guessed()
        meetings.mergeVoices(joined, "s1", into: "s2")
        check("a guess stays a guess when its voice is joined to another, and teaches nothing",
            bench.name(joined, 0) == "Marek" && bench.source(joined, "s2") == "recognized" && bench.person("Marek") == nil, bench.source(joined, "s2"))
        let refused = guessed()
        meetings.setSpeakerName(refused, speaker: "s1", name: "")
        check("removing a recognized name turns it down", bench.details(refused).rejected?["s1"] == ["marek"], "")

        // An old list says nothing about who put a name on it.
        let old = bench.meeting(["s1": ana])
        store.updateMeeting(old) {
            $0.details.voices = ["s1": ana]
            $0.details.heard = nil
            $0.details.people = ["Dana", "Chris"]
            $0.details.speakerNames = ["s1": "Dana"]
            $0.details.recognized = ["s1"]
        }
        meetings.setSpeakerName(old, speaker: "s1", name: "Chris")
        check("people typed in an older version stay in the list", bench.details(old).people == ["Dana", "Chris"], "\(bench.details(old).people)")

        // A voice nobody has any more.
        let moved = bench.meeting(["s1": ana, "s2": ben])
        meetings.moveLines(moved, [store.segments(of: moved)[1].id], to: "s1")
        meetings.moveLines(moved, [store.segments(of: moved)[0].id], to: nil, name: "Tomas")
        check("somebody new does not get the print of a voice that was emptied", store.meeting(moved)?.voiceSamples(bench.speaker(moved, 0)).isEmpty == true, bench.speaker(moved, 0))
    }

    // MARK: Me

    private static func me(_ bench: Bench, _ check: Check) {
        let (store, meetings) = (bench.store, bench.meetings)
        let id = bench.meeting(["s1": ana, "s2": mine])
        meetings.mergeVoices(id, "s1", into: MeetingSegment.me)
        meetings.mergeVoices(id, "s2", into: MeetingSegment.me)
        check("the second This Is Me corrects the first",
            bench.speaker(id, 0) != MeetingSegment.me && bench.speaker(id, 10) == MeetingSegment.me, "\(bench.speaker(id, 0)), \(bench.speaker(id, 10))")
        check("and only the right voice is taught",
            store.ownerVoice.samples.count == 1 && VoicePrints.similarity(store.ownerVoice.samples[0].print, mine) > 0.99, "\(store.ownerVoice.samples.count)")
        meetings.undoCorrection(id)
        check("which can be undone", bench.speaker(id, 0) == MeetingSegment.me && bench.speaker(id, 10) == "s2", "")
        bench.finish()

        let guest = bench.meeting([MeetingSegment.me: ana, "s1": ben])
        meetings.setSpeakerName(guest, speaker: MeetingSegment.me, name: "Dana")
        let mineLine = store.segments(of: guest).first { $0.speaker == "s1" }?.id ?? ""
        meetings.moveLines(guest, [mineLine], to: nil, name: "me")
        check("a line of mine is mine, also when the first voice at the microphone was somebody else",
            bench.name(guest, 10) == "Me" && bench.name(guest, 0) == "Dana" && bench.details(guest).markedMine == [mineLine], "\(bench.name(guest, 0)), \(bench.name(guest, 10))")
        meetings.undoCorrection(guest)
        check("and undo puts both back", bench.name(guest, 0) == "Dana" && bench.name(guest, 10) == "Speaker 1" && bench.person("Dana")?.knowsVoice == true, "")
        meetings.moveLines(guest, [mineLine], to: MeetingSegment.me)
        check("a line given to them is not marked as mine", bench.name(guest, 10) == "Dana" && bench.details(guest).markedMine == nil, "")
        bench.finish()
    }

    // MARK: The Directory

    private static func directory(_ bench: Bench, _ check: Check) {
        defer { bench.finish() }
        let (store, meetings) = (bench.store, bench.meetings)
        store.saveTerms([VocabularyTerm(text: "Zofia", aliases: ["Sophia"]), VocabularyTerm(text: "Acme", kind: .company)])
        let id = bench.meeting(["s1": ana, "s2": ben])
        meetings.setSpeakerName(id, speaker: "s1", name: "Zofia")
        check("a name that was in the Directory as a term learns the voice",
            bench.person("Zofia")?.knowsVoice == true && bench.person("Zofia")?.aliases == ["Sophia"] && store.terms.filter { $0.text == "Zofia" }.count == 1, "")
        meetings.undoCorrection(id)
        check("undo makes it a term again", store.terms.first { $0.text == "Zofia" }?.kind == .term, "")
        meetings.setSpeakerName(id, speaker: "s2", name: "Acme")
        check("a company stays a company", bench.person("Acme")?.knowsVoice == true && store.terms.contains { $0.text == "Acme" && $0.kind == .company }, "")
    }

    // MARK: Saved by 0.2

    private static func saved(_ bench: Bench, _ check: Check) {
        defer { bench.finish() }
        let (store, meetings) = (bench.store, bench.meetings)
        func old(_ json: String) -> String {
            let id = bench.meeting([("s1", .system, 0, 8, "one voice on this call"), ("s2", .system, 10, 18, "and another one here")])
            guard let details = try? JSONDecoder().decode(Meeting.Details.self, from: Data(json.utf8)) else { return id }
            store.updateMeeting(id) { $0.details = details }
            return id
        }
        let rest = old(#"{"title":"","autoTitle":true,"people":["Dana","Chris"],"speakerNames":{"s1":"Chris","s2":"Dana"},"voices":{"s1":[1,0,0],"s2":[0,1,0]},"recognized":["s1"]}"#)
        let typed = old(#"{"title":"","autoTitle":true,"people":["Chris"],"speakerNames":{"s1":"Chris","s2":"Dana"},"voices":{"s1":[1,0,0],"s2":[0,1,0]},"recognized":["s1"]}"#)
        try? store.reload()
        check("a name 0.2 worked out from who was left is not the user's word", bench.source(rest, "s2") == "recognized", bench.source(rest, "s2"))
        let waiting = old(#"{"title":"","autoTitle":true,"people":["Dana","Chris","Eve"],"speakerNames":{"s1":"Chris","s2":"Dana"},"voices":{"s1":[1,0,0],"s2":[0,1,0]},"recognized":["s1"]}"#)
        let dropped = old(#"{"title":"","autoTitle":true,"people":["Ben","Chris"],"speakerNames":{"s1":"Chris","s2":"Ben","s3":"Dana"},"voices":{"s1":[1,0,0],"s2":[0,1,0]},"recognized":["s1"]}"#)
        try? store.reload()
        check("nor is one it could not have worked out made a guess", bench.source(waiting, "s2") == "given" && bench.source(dropped, "s2") == "given", "")
        check("one the user typed is", bench.source(typed, "s2") == "given", "")
        meetings.setSpeakerName(rest, speaker: "s1", name: "Chris")
        try? store.reload()
        check("and a name confirmed since stays confirmed", bench.source(rest, "s1") == "given" && bench.source(rest, "s2") == "recognized", "")
        meetings.setSpeakerName(rest, speaker: "s1", name: "Dana")
        check("correcting the first voice does not join two people", bench.speaker(rest, 0) != bench.speaker(rest, 10) && bench.name(rest, 0) == "Dana" && bench.name(rest, 10) != "Dana", "")
    }

    // MARK: Named during the call

    private static func live(_ bench: Bench, _ check: Check) async {
        let (store, meetings) = (bench.store, bench.meetings)
        let long = Array(repeating: "and then we went through the whole plan again", count: 8).joined(separator: " ")
        func named(_ name: String, _ start: Double, _ end: Double, me: Bool = false, track: Int = 1) -> Meeting.LiveName {
            .init(name: name, isMe: me, spots: [.init(track: track, start: start, end: end)])
        }

        // Somebody says a few seconds, is named, and another person talks for the rest.
        bench.teach("Dana", ana)
        bench.hear(call: [(0, ben, [0..<3.5]), (1, ana, [5..<320])], seconds: 330)
        for cut in [false, true] {
            let id = bench.meeting([(MeetingSegment.them, .system, 0, 3.4, "hi this is Gil I will get Dana"), (MeetingSegment.them, .system, 5, 160, long), (MeetingSegment.them, .system, 165, 318, long)], done: false)
            store.updateMeeting(id) {
                $0.details.liveNames = [named("Gil", 0, 3.4)]
                if !cut { $0.details.liveUntil = [1: 318] }
            }
            await meetings.recoverUnfinished()
            check("a brief voice named during the call keeps its name to itself" + (cut ? ", also after a crash" : ""),
                bench.name(id, 0) == "Gil" && bench.name(id, 5) == "Dana" && bench.name(id, 165) == "Dana", "\([0, 5, 165].map { bench.name(id, $0) })")
            check("and teaches nobody else's voice" + (cut ? ", also after a crash" : ""),
                bench.person("Dana")?.knowsVoice == true && bench.person("Gil")?.voiceProfile.samples.contains { VoicePrints.similarity($0.print, ana) > 0.5 } != true, "")
        }
        // The same, with both heard as one voice.
        bench.hear(call: [(0, ana, [0..<3.5, 5..<320])], seconds: 330)
        let one = bench.meeting([(MeetingSegment.them, .system, 0, 3.4, "hi this is Gil I will get Dana"), (MeetingSegment.them, .system, 5, 160, long)], done: false)
        store.updateMeeting(one) {
            $0.details.liveNames = [named("Gil", 0, 3.4)]
            $0.details.liveUntil = [1: 160]
        }
        await meetings.recoverUnfinished()
        check("what was said after a name was given counts too", bench.name(one, 0) == "Gil" && bench.name(one, 5) != "Gil", "\(bench.name(one, 5))")

        // A few words inside somebody else's line.
        let inside = bench.meeting([(MeetingSegment.them, .system, 0, 20, "we could send it on Monday then yes sounds good to me and after that we look at the rest of it")], done: false)
        store.updateMeeting(inside) {
            $0.details.liveNames = [named("Gil", 7, 11)]
            $0.details.liveUntil = [1: 20]
        }
        let words = store.segments(of: inside).map(\.text).joined(separator: " ")
        await meetings.recoverUnfinished()
        let pieces = store.segments(of: inside)
        check("a name given to a few words inside a line is not lost",
            pieces.contains { store.meeting(inside)?.name(for: $0.speaker) == "Gil" } && pieces.map(\.text).joined(separator: " ") == words, "\(pieces.count)")
        bench.finish()

        // Two people with one name.
        bench.hear(call: [(0, ana, [0..<20]), (1, ben, [25..<45])])
        let lines: [Line] = [(MeetingSegment.them, .system, 0, 18, "the first of the two on this call"), (MeetingSegment.them, .system, 25, 43, "and the second one with that name")]
        let twins = bench.meeting(lines, done: false)
        store.updateMeeting(twins) { $0.details.liveNames = [.init(name: "Chris", isMe: false, spots: [.init(track: 1, start: 0, end: 18), .init(track: 1, start: 25, end: 43)])] }
        await meetings.recoverUnfinished()
        meetings.undoCorrection(twins)
        check("joining two voices because of one name can be undone", bench.speaker(twins, 0) != bench.speaker(twins, 25), "")

        // One typed name, and the user gives it to somebody at the microphone.
        meetings.savedSource = { _, blank in
            var source = blank
            source.voices = VoiceTests.track(60, blank.track == .mic ? [(0, cho, [0..<20])] : [(0, ben, [25..<45])])
            return source
        }
        let swapped = bench.meeting([(MeetingSegment.me, .mic, 0, 18, "I am a guest at this microphone today"), (MeetingSegment.them, .system, 25, 43, "and I am the one who called in")], done: false)
        store.updateMeeting(swapped) {
            $0.details.people = ["Hana"]
            $0.details.liveNames = [named("Gus", 25, 43), named("Hana", 0, 18, track: 0)]
        }
        await meetings.recoverUnfinished()
        check("two names from the call stay two people when one was typed before it", bench.name(swapped, 0) == "Hana" && bench.name(swapped, 25) == "Gus", "\(bench.name(swapped, 0)), \(bench.name(swapped, 25))")

        // Somebody was taken for me by voice, and I am on the call.
        store.saveOwnerVoice(OwnerVoice(samples: (0..<3).map { _ in VoiceSample(print: cho, seconds: 9, source: .dictation) }))
        let crossed = bench.meeting([(MeetingSegment.me, .mic, 0, 18, "I am a guest at this microphone today"), (MeetingSegment.them, .system, 25, 43, "and I am the one who called in")], done: false)
        store.updateMeeting(crossed) { $0.details.liveNames = [named("", 25, 43, me: true), named("Hana", 0, 18, track: 0)] }
        await meetings.recoverUnfinished()
        check("me and a guest taken for me are told right", bench.name(crossed, 0) == "Hana" && bench.name(crossed, 25) == "Me", "\(bench.name(crossed, 0)), \(bench.name(crossed, 25))")
        store.forgetOwnerVoice()

        // "This is me", and then my voice is forgotten, before the call ends.
        let unsaid = bench.meeting([(MeetingSegment.me, .mic, 0, 18, "this is me at the microphone today")], done: false)
        store.updateMeeting(unsaid) { $0.details.liveNames = [named("", 0, 18, me: true, track: 0)] }
        store.forgetOwnerVoice()
        store.ownerForgotten = nil
        await meetings.recoverUnfinished()
        meetings.undoCorrection(unsaid)
        check("my forgotten voice is not learned after the call, nor by undo",
            store.ownerVoice.samples.isEmpty && store.meeting(unsaid)?.voiceKeys.isEmpty == true, "")
        bench.hear(call: [(0, ana, [0..<20]), (1, ben, [25..<45])])

        // Forgotten before the call ended.
        bench.teach("Priya", VoiceTests.voice(6))
        let gone = bench.meeting(lines, done: false)
        store.updateMeeting(gone) { $0.details.liveNames = [named("Priya", 0, 18)] }
        store.deleteTerms([bench.person("Priya")?.id ?? ""])
        // As after a crash: only what the meeting remembers tells.
        store.forgotten = [:]
        await meetings.recoverUnfinished()
        check("someone forgotten during the call is not learned again after it",
            bench.name(gone, 0) == "Priya" && bench.person("Priya") == nil && store.meeting(gone)?.voiceSamples(bench.speaker(gone, 0)).isEmpty == true, "")

        // Renamed in the Directory, and typed by the old name.
        bench.finish()
        bench.hear(call: [(0, ana, [0..<20]), (1, ben, [25..<45])])
        var dana = VocabularyTerm(text: "Dana", kind: .person)
        dana.rename(to: "Dana Lopez")
        dana.updateVoice { $0.add([VoiceSample(print: ana, seconds: 60, source: .call)]) }
        store.saveTerms([dana])
        let renamed = bench.meeting(lines, done: false)
        store.updateMeeting(renamed) { $0.details.people = ["Dana"] }
        await meetings.recoverUnfinished()
        check("someone renamed in the Directory is one person",
            bench.name(renamed, 0) == "Dana Lopez" && bench.details(renamed).people == ["Dana"] && bench.source(renamed, bench.speaker(renamed, 25)) == "unknown",
            "\(bench.details(renamed).people), \(bench.source(renamed, bench.speaker(renamed, 25)))")
        bench.finish()
        bench.teach("Ana", ana)
        bench.hear(call: [(0, ana, [0..<20]), (1, ben, [25..<45])])
        let invited = bench.meeting(lines, done: false)
        store.updateMeeting(invited) {
            $0.details.people = ["Ana Lopez"]
            $0.details.peopleFromCalendar = true
        }
        await meetings.recoverUnfinished()
        check("the other voice is not asked to be somebody with the same first name",
            bench.name(invited, 0) == "Ana" && bench.source(invited, bench.speaker(invited, 25)) == "unknown", bench.source(invited, bench.speaker(invited, 25)))
        bench.finish()
    }

    // MARK: Too few words to judge

    private static func doubtful(_ bench: Bench, _ model: AppModel, _ check: Check) async {
        let (store, meetings) = (bench.store, bench.meetings)
        let long = Array(repeating: "and then we went through the whole plan again", count: 8).joined(separator: " ")
        // Somebody answers inside a line of Dana's and says one line of their own.
        bench.hear(call: [(0, ana, [0..<100, 102..<300, 312..<400]), (1, ben, [100..<102, 305..<307])], seconds: 400)
        let id = bench.meeting([
            (MeetingSegment.them, .system, 0, 99, long),
            (MeetingSegment.them, .system, 99, 105, "are you there yes fine now let us go"),
            (MeetingSegment.them, .system, 110, 299, long),
            (MeetingSegment.them, .system, 305, 307, "I will send the lanterns"),
            (MeetingSegment.them, .system, 312, 399, long + " I will order the ropes."),
        ], done: false)
        let said = store.segments(of: id).map(\.text).joined(separator: " ")
        await meetings.recoverUnfinished()
        meetings.setSpeakerName(id, speaker: bench.speaker(id, 0), name: "Dana")
        func unsure() -> [MeetingSegment] { store.segments(of: id).filter { bench.details(id).unsure?.contains($0.id) == true } }
        func turns() -> [Meeting.Turn] { Meeting.turns(meetings.shown(store.meeting(id)!).segments) }
        check("words of a voice too short to judge are marked, also inside a line",
            unsure().count == 2 && unsure().allSatisfy { $0.text.wordCount <= 5 } && store.segments(of: id).map(\.text).joined(separator: " ") == said, "\(unsure().map(\.text))")
        let doubt = turns().first { $0.text == "I will send the lanterns" }
        check("they are shown as a guess, next to the name they went to", doubt.map { store.meeting(id)!.name(for: $0.speaker) } == "Someone" && bench.source(id, doubt?.speaker ?? "") == "maybe Dana", bench.source(id, doubt?.speaker ?? ""))
        check("what is shared does not put them under a name",
            meetings.markdown(id)?.contains("**Someone** [5:05]: I will send the lanterns") == true && meetings.markdown(id)?.contains("- People: Dana\n") == true, "")
        func find(_ text: String, _ person: String? = nil) -> [SearchHit] { store.index.searchNow(text, filter: SearchFilter(person: person, source: .meeting), limit: .max).hits }
        check("search shows them as a guess and not as theirs", find("lanterns", "dana").isEmpty && find("lanterns").first?.guess == "Dana" && find("lanterns").first?.speaker == "Someone", "")
        func page() -> PersonPage {
            let book = PeopleBook(terms: store.terms, ownName: "")
            return store.index.pageNow(book.person(named: "Dana")!, book)
        }
        check("a promise among them is nobody's promise", page().tasks.count == 1 && page().tasks[0].text.contains("ropes"), "\(page().tasks.count)")
        let material = MeetingNotes.material(store.meeting(id)!, store.segments(of: id), terms: [])
        check("nor is it in the notes", material.transcript.contains("Someone: I will send the lanterns") && material.people == ["Dana"], "\(material.people)")
        let evidence = await store.index.evidence(for: MeetingQuestion("What about the lanterns?", people: []), base: SearchFilter())
        check("an answer from them is uncertain", evidence.lines.first { $0.text.contains("lanterns") }?.isUnnamed == true, "")

        let line = unsure().last!.id
        meetings.moveLines(id, [line], to: bench.speaker(id, 0))
        check("saying that it was them settles it", unsure().count == 1 && find("lanterns", "dana").count == 1 && page().tasks.count == 2, "")
        meetings.undoCorrection(id)
        check("which can be undone", unsure().count == 2 && find("lanterns", "dana").isEmpty, "")
        meetings.moveLines(id, [line], to: nil, name: "Gil")
        check("and so does giving it to somebody else", unsure().count == 1 && find("lanterns", "gil").count == 1, "")
        meetings.mergeVoices(id, bench.speaker(id, 0), into: MeetingSegment.me)
        check("naming the voice says nothing about them", unsure().count == 1 && bench.details(id).markedMine?.contains(unsure()[0].id) == false, "")
        try? store.reload()
        check("the mark is kept", unsure().count == 1, "")
        bench.finish()

        // The same voice, named during the call: no doubt left.
        bench.hear(call: [(0, ana, [0..<100, 102..<300, 312..<400]), (1, ben, [100..<102, 305..<307])], seconds: 400)
        let named = bench.meeting([(MeetingSegment.them, .system, 0, 99, long), (MeetingSegment.them, .system, 110, 299, long), (MeetingSegment.them, .system, 305, 307, "I will send the lanterns")], done: false)
        store.updateMeeting(named) { $0.details.liveNames = [.init(name: "Gil", isMe: false, spots: [.init(track: 1, start: 305, end: 307)])] }
        await meetings.recoverUnfinished()
        check("a voice named during the call carries no mark", bench.name(named, 305) == "Gil" && bench.details(named).unsure == nil, "")
        // Named for one of its lines only, and for the start of another.
        for (spots, sure, doubtful) in [([(305.0, 307.0)], "I will send the lanterns", "and I will bring the longer ladder too for all of us"), ([(330.0, 331.0)], "and I will bring the", "longer ladder too for all of us")] {
            bench.hear(call: [(0, ana, [0..<100, 110..<300, 340..<400]), (1, ben, [305..<307, 330..<332.4])], seconds: 400)
            let part = bench.meeting([(MeetingSegment.them, .system, 0, 99, long), (MeetingSegment.them, .system, 110, 299, long), (MeetingSegment.them, .system, 305, 307, "I will send the lanterns"),
                (MeetingSegment.them, .system, 330, 332.4, "and I will bring the longer ladder too for all of us")], done: false)
            store.updateMeeting(part) { $0.details.liveNames = [.init(name: "Gil", isMe: false, spots: spots.map { .init(track: 1, start: $0.0, end: $0.1) })] }
            await meetings.recoverUnfinished()
            let marked = Meeting.turns(meetings.shown(store.meeting(part)!).segments).map { (store.meeting(part)!.name(for: $0.speaker), $0.text) }
            check("only the rest of a voice that was named for some of its words is in doubt",
                marked.contains { $0.0 == "Gil" && $0.1 == sure } && marked.contains { $0.0 == "Someone" && $0.1.hasSuffix(doubtful) }, "\(marked.dropFirst(2))")
        }
        bench.finish()

        // Mine, and then told apart again.
        let own = bench.meeting([("s1", .system, 0, 99, long), ("s1", .system, 305, 307, "I will send the lanterns")], ["s1": ana])
        meetings.moveLines(own, [store.segments(of: own)[1].id], to: nil, name: "me")
        bench.hear(call: [(0, ana, [0..<300]), (1, ben, [305..<307])], seconds: 400)
        await meetings.separateAgain(own)
        check("a line that is mine is not put in doubt again", bench.details(own).unsure == nil && bench.details(own).markedMine?.count == 1, "\(bench.details(own).unsure?.count ?? 0)")
        bench.finish()
    }

    // MARK: Recordings, files and names together

    private static func together(_ bench: Bench, _ model: AppModel, _ check: Check) async {
        let (store, meetings) = (bench.store, bench.meetings)
        let folder = Paths.root.appendingPathComponent("vault", isDirectory: true)
        let before = bench.settings.meetingExportFolderPath
        bench.settings.meetingExportFolderPath = folder.path
        defer {
            bench.settings.meetingExportFolderPath = before
            try? FileManager.default.removeItem(at: folder)
        }
        func files(_ id: String) -> [String] {
            let day = String(store.meeting(id)?.markdownFileName.prefix(10) ?? "")
            return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(day) }
        }
        let old = bench.meeting(["s1": VoiceTests.voice(0, mix: 0.1)])
        store.updateMeeting(old) { $0.createdAt = Date().addingTimeInterval(-5 * 86_400) }
        let first = meetings.exportMarkdown(old)
        let text = first.flatMap { try? Data(contentsOf: $0) }
        let id = bench.meeting(["s1": ana])
        meetings.setSpeakerName(id, speaker: "s1", name: "Jon")
        meetings.acceptEarlier()
        check("a name spread to an earlier meeting does not touch its file", bench.name(old, 0) == "Jon" && first.flatMap { try? Data(contentsOf: $0) } == text && files(old).count == 1, "\(files(old))")
        meetings.setSpeakerName(id, speaker: "s1", name: "John")
        check("a corrected name leaves one file", files(id).count == 1 && files(id)[0].contains("John"), "\(files(id))")
        meetings.undoCorrection(id)
        check("undoing it too", files(id).count == 1 && files(id)[0].contains("Jon."), "\(files(id))")
        bench.hear(call: [(0, ana, [0..<20])])
        await meetings.separateAgain(id)
        check("and telling apart again", files(id).count == 1, "\(files(id))")
        meetings.setSpeakerName(old, speaker: "s1", name: "Kim")
        check("a name given there itself replaces that file", files(old).count == 1 && files(old)[0].contains("Kim"), "\(files(old))")

        // Written at home, changed on a journey.
        let zone = NSTimeZone.default
        defer { NSTimeZone.default = zone }
        for title in ["Weekly sync", ""] {
            NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
            let away = bench.meeting(["s1": ana])
            store.updateMeeting(away) {
                $0.createdAt = Date(timeIntervalSince1970: 1_765_503_000)
                $0.details.title = title
                $0.details.autoTitle = false
            }
            let home = meetings.exportMarkdown(away)
            NSTimeZone.default = TimeZone(identifier: "Europe/Berlin")!
            meetings.setSpeakerName(away, speaker: "s1", name: "Lou")
            let now = bench.details(away).exported?.name
            check("a file keeps its day when a name is corrected in another time zone",
                now == home?.lastPathComponent && now?.hasPrefix("2025-12-11") == true && home.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.contains("**Lou**") == true, "\(home?.lastPathComponent ?? ""), \(now ?? "")")
            if let home { try? FileManager.default.removeItem(at: home) }
        }
        bench.finish()

        // Forgotten while a recording with no text at all waits for its next try.
        bench.teach("Priya", ana)
        let waiting = bench.meeting([], done: false)
        store.updateMeeting(waiting) {
            $0.status = .failed
            $0.details.people = ["Priya"]
            $0.details.missed = [.init(track: 1, start: 0, end: 18)]
        }
        store.deleteTerms([bench.person("Priya")?.id ?? ""])
        // As after a restart.
        store.forgotten = [:]
        let (segment, times) = VoiceTests.said(.system, 0, 18, "the line that failed at first and works now", meeting: waiting)
        store.addSegment(segment)
        store.saveWords(times, for: segment)
        bench.hear(call: [(0, ana, [0..<20])])
        await meetings.finish(waiting)
        check("a voice forgotten while its recording waits is not learned when it is tried again",
            store.meeting(waiting)?.status == .done && bench.name(waiting, 0) == "Priya" && bench.person("Priya") == nil && store.meeting(waiting)?.voiceKeys.isEmpty == true, "\(store.meeting(waiting)?.voiceKeys ?? [])")
        bench.finish()

        // Failed once more in between, and restarted.
        bench.teach("Priya", ana)
        let twice = bench.meeting([], done: false)
        store.updateMeeting(twice) {
            $0.status = .failed
            $0.details.people = ["Priya"]
            $0.details.missed = [.init(track: 0, start: 0, end: 18)]
        }
        store.deleteTerms([bench.person("Priya")?.id ?? ""])
        await meetings.finish(twice)
        check("a try that fails does not forget who was forgotten", bench.details(twice).forgottenNames?.contains("priya") == true, "\(store.meeting(twice)?.status.rawValue ?? "")")
        bench.finish()

        // Quit after a line was saved and before its voice was known.
        let speech = model.models.speech
        model.models.speech = .ready
        defer { model.models.speech = speech }
        func cutShort() -> String {
            let id = bench.meeting([("s1", .mic, 0, 18, "I am a guest at this microphone today"), ("s2", .mic, 20, 28, "and I live here all year")], ["s1": ana, "s2": ben])
            let (saved, times) = VoiceTests.said(.mic, 40, 58, "I will bring the long table tomorrow", meeting: id)
            store.addSegment(saved)
            store.saveWords(times, for: saved)
            store.updateMeeting(id) { $0.details.missed = [.init(track: 0, start: 40, end: 58)] }
            return id
        }
        let unheard = cutShort()
        meetings.savedSource = { _, _ in nil }
        await meetings.transcribeMissed(unheard)
        check("a line nobody listened to is not put under me as if it were sure", bench.source(unheard, store.meeting(unheard)!.marked(store.segments(of: unheard)).last!.speaker) == "maybe Me", "")
        let deaf = cutShort()
        let (caller, callerTimes) = VoiceTests.said(.system, 30, 38, "and I am the one on the call", meeting: deaf)
        store.addSegment(caller)
        store.saveWords(callerTimes, for: caller)
        meetings.savedSource = { _, blank in
            guard blank.track == .system else { return nil }
            var source = blank
            source.voices = VoiceTests.track(60, [(0, cho, [30..<39])])
            return source
        }
        await meetings.transcribeMissed(deaf)
        check("nor when only the other recording could be listened to", bench.details(deaf).unsure?.count == 1, "")
        let moved = cutShort()
        meetings.moveLines(moved, [store.segments(of: moved).last!.id], to: "s2")
        let quit = cutShort()
        meetings.savedSource = { _, blank in
            var source = blank
            source.voices = VoiceTests.track(60, [(0, ana, [0..<20, 40..<59]), (1, ben, [20..<30])])
            return source
        }
        await meetings.transcribeMissed(moved)
        check("a line I moved in the meantime stays where I put it", bench.speaker(moved, 40) == "s2", bench.speaker(moved, 40))
        await meetings.transcribeMissed(quit)
        check("and gets its voice at the next try", bench.speaker(quit, 40) == "s1" && bench.details(quit).unsure == nil && bench.details(quit).missed == nil, bench.speaker(quit, 40))
        bench.finish()

        // Speech that only became text after the call says nothing against a name given during it.
        let long = Array(repeating: "and then we went through the whole plan again", count: 4).joined(separator: " ")
        bench.hear(call: [(0, ana, [0..<100])], seconds: 110)
        let late = bench.meeting([(MeetingSegment.them, .system, 0, 10, "hello this is Gil from the workshop"), (MeetingSegment.them, .system, 12, 98, long)], done: false)
        store.updateMeeting(late) {
            $0.details.liveNames = [.init(name: "Gil", isMe: false, spots: [.init(track: 1, start: 0, end: 10)])]
            $0.details.liveUntil = [1: 98]
        }
        meetings.lateSpots[late] = [.init(track: 1, start: 12, end: 98)]
        await meetings.recoverUnfinished()
        check("a line that was tried again goes to the voice it belongs to, with its name", bench.name(late, 12) == "Gil" && meetings.lateSpots[late] == nil, bench.name(late, 12))
        bench.finish()

        // A line added later to a voice whose print was forgotten.
        let mine = bench.meeting([(MeetingSegment.me, .mic, 0, 18, "I talk at my own microphone today")], [MeetingSegment.me: Self.mine])
        store.forgetOwnerVoice()
        let known = Set(store.segments(of: mine).map(\.id))
        let (more, words) = VoiceTests.said(.mic, 25, 43, "and this is what could not be transcribed", meeting: mine)
        store.addSegment(more)
        store.saveWords(words, for: more)
        meetings.savedSource = { _, blank in
            var source = blank
            source.voices = VoiceTests.track(60, [(0, Self.mine, [0..<45])])
            return source
        }
        await meetings.placeLines(mine, besides: known)
        check("lines added later do not bring a forgotten print back", bench.name(mine, 25) == "Me" && store.meeting(mine)?.voiceKeys.isEmpty == true, "")
        bench.finish()
    }

    // MARK: Telling apart again

    private static func again(_ bench: Bench, _ check: Check) async {
        let (store, meetings) = (bench.store, bench.meetings)
        let first: Line = ("s1", .system, 0, 18, "the first of the two on this call")
        let second: Line = ("s2", .system, 25, 43, "and the second one has more to say about it")

        // Two named voices are now heard as one.
        let mixed = bench.meeting([first, second], ["s1": ana, "s2": ben])
        meetings.setSpeakerName(mixed, speaker: "s1", name: "Dana")
        meetings.setSpeakerName(mixed, speaker: "s2", name: "Chris")
        bench.hear(call: [(0, cho, [0..<45])])
        await meetings.separateAgain(mixed)
        check("a name that no longer fits a voice becomes a question", bench.source(mixed, bench.speaker(mixed, 0)) == "maybe Chris", bench.source(mixed, bench.speaker(mixed, 0)))
        check("and leaves the title until it is answered", store.meeting(mixed)?.title.hasPrefix("Meeting with") == false, store.meeting(mixed)?.title ?? "")
        bench.finish()

        // One named voice was two people.
        var same = second
        same.speaker = "s1"
        let both = bench.meeting([first, same], ["s1": ana])
        meetings.setSpeakerName(both, speaker: "s1", name: "Dana")
        bench.hear(call: [(0, ana, [0..<20]), (1, ben, [25..<45])])
        await meetings.separateAgain(both)
        let names = [bench.source(both, bench.speaker(both, 0)), bench.source(both, bench.speaker(both, 25))]
        check("one name is not given to two different voices", names == ["given", "unknown"], "\(names)")
        check("and only one of them is taught", bench.person("Dana")?.voiceProfile.samples.count == 1, "")
        bench.finish()

        // Forgotten since.
        let gone = bench.meeting([first, second], ["s1": ana, "s2": ben])
        meetings.setSpeakerName(gone, speaker: "s1", name: "Priya")
        store.forgetVoices(of: [bench.person("Priya")?.id ?? ""])
        // As after a restart: only what the meeting remembers tells.
        store.forgotten = [:]
        bench.hear(call: [(0, ana, [0..<20]), (1, ben, [25..<45])])
        await meetings.separateAgain(gone)
        check("telling apart again does not learn a forgotten voice",
            bench.name(gone, 0) == "Priya" && bench.person("Priya")?.knowsVoice == false && store.meeting(gone)?.voiceSamples(bench.speaker(gone, 0)).isEmpty == true, "")
        bench.finish()

        // Forgotten, and now heard as two voices.
        let parts = bench.meeting([first, same], ["s1": ana])
        meetings.setSpeakerName(parts, speaker: "s1", name: "Priya")
        store.forgetVoices(of: [bench.person("Priya")?.id ?? ""])
        bench.hear(call: [(0, ana, [0..<20]), (1, ben, [25..<45])])
        await meetings.separateAgain(parts)
        check("a forgotten voice that comes out in parts leaves no print", store.meeting(parts)?.voiceKeys.isEmpty == true, "\(store.meeting(parts)?.voiceKeys ?? [])")
        bench.finish()

        // One line of a longer voice that the user said is theirs.
        let mineToo = bench.meeting([first, ("s1", .system, 25, 43, "I will bring the ladder to the shed on Friday")], ["s1": ana])
        meetings.setSpeakerName(mineToo, speaker: "s1", name: "Dana")
        meetings.moveLines(mineToo, [store.segments(of: mineToo)[1].id], to: nil, name: "me")
        bench.hear(call: [(0, ana, [0..<45])])
        await meetings.separateAgain(mineToo)
        check("a line I said is mine does not go back to somebody else", bench.name(mineToo, 25) == "Me" && bench.name(mineToo, 0) == "Dana", "\(bench.name(mineToo, 0)), \(bench.name(mineToo, 25))")
        bench.finish()

        // A whole voice the user said is theirs, with a line in it that never was.
        let lumped = bench.meeting([
            ("s1", .mic, 0, 18, "I would start with the plan and then the shed"), ("s1", .mic, 25, 33, "that line was the guest"),
            ("s2", .mic, 40, 60, "the guest has a lot more to say about all of this and goes on"),
            ("s2", .mic, 65, 85, "and on and on until everybody has heard about the shed twice"),
        ], ["s1": mine, "s2": ben])
        meetings.mergeVoices(lumped, "s1", into: MeetingSegment.me)
        bench.hear(mic: [(0, mine, [0..<19]), (1, ben, [25..<34, 40..<61, 65..<86])], seconds: 90)
        await meetings.separateAgain(lumped)
        check("a line that was never mine can leave a voice I confirmed",
            bench.name(lumped, 0) == "Me" && bench.name(lumped, 25) == bench.name(lumped, 40) && bench.name(lumped, 40) != "Me"
                && bench.details(lumped).markedMine?.count == 1, "\(bench.name(lumped, 0)), \(bench.name(lumped, 25)), \(bench.name(lumped, 40))")
        bench.finish()

        // The same with a scrap that is too short to judge: it stays a question.
        let scrap = VoicePrints.normalized(zip(Self.mine, Self.cho).map { $0 * 0.6 + $1 * 0.8 })
        let doubtful = bench.meeting([
            ("s1", .mic, 0, 18, "I would start with the plan and then the shed"), ("s1", .mic, 25, 26.2, "since the storm"),
            ("s2", .mic, 40, 60, "the guest has a lot more to say about all of this and goes on"),
        ], ["s1": Self.mine, "s2": ben])
        meetings.mergeVoices(doubtful, "s1", into: MeetingSegment.me)
        bench.hear(mic: [(0, Self.mine, [0..<19]), (1, ben, [40..<59]), (2, scrap, [25..<26.2])])
        await meetings.separateAgain(doubtful)
        let short = store.segments(of: doubtful).first { $0.start == 25 }?.id ?? ""
        check("a doubtful line in a voice I confirmed is not made sure",
            bench.details(doubtful).unsure == [short] && bench.details(doubtful).markedMine?.contains(short) == false, "\(bench.details(doubtful).unsure?.count ?? 0)")
        bench.finish()

        // Whoever was first taken for the user has a name, and one line in it is the user's.
        let taken = bench.meeting([
            (MeetingSegment.me, .mic, 0, 18, "Carl talks at the microphone for a good while"), (MeetingSegment.me, .mic, 25, 43, "and this line is mine and nobody else's"),
            (MeetingSegment.me, .mic, 45, 58, "then Carl goes on about the shed again"),
        ], [MeetingSegment.me: ben])
        meetings.setSpeakerName(taken, speaker: MeetingSegment.me, name: "Carl")
        let mineLine = store.segments(of: taken)[1].id
        meetings.moveLines(taken, [mineLine], to: nil, name: "me")
        bench.hear(mic: [(0, ben, [0..<59])])
        await meetings.separateAgain(taken)
        check("a line I picked stays mine when somebody else has the microphone", bench.name(taken, 25) == "Me" && bench.name(taken, 0) == "Carl" && bench.name(taken, 45) == "Carl",
            "\(bench.name(taken, 0)), \(bench.name(taken, 25)), \(bench.name(taken, 45))")
        meetings.setSpeakerName(taken, speaker: MeetingSegment.me, name: "Dana")
        check("saying it was somebody else after all takes the pick back", bench.details(taken).pickedMine == nil, "\(bench.details(taken).pickedMine ?? [])")
        meetings.undoCorrection(taken)
        check("and undo brings it back", bench.details(taken).pickedMine == [mineLine], "")
        bench.finish()

        // Named without ever having had a print.
        let quiet = bench.meeting([first, second], ["s2": ben])
        meetings.setSpeakerName(quiet, speaker: "s1", name: "Carl")
        bench.hear(call: [(0, ana, [0..<20]), (1, ben, [25..<45])])
        await meetings.separateAgain(quiet)
        check("a voice that never had a print is learned once it has one", bench.name(quiet, 0) == "Carl" && bench.person("Carl")?.knowsVoice == true, "")
        bench.finish()

        // Known to be me by voice, with a line of another voice I had marked.
        store.saveOwnerVoice(OwnerVoice(samples: (0..<3).map { _ in VoiceSample(print: mine, seconds: 9, source: .dictation) }))
        let known = bench.meeting([(MeetingSegment.me, .system, 0, 18, "the first of the two on this call"), second], [MeetingSegment.me: mine, "s2": ben])
        meetings.moveLines(known, [store.segments(of: known)[1].id], to: MeetingSegment.me)
        bench.hear(call: [(0, mine, [0..<20]), (1, ben, [25..<45])])
        await meetings.separateAgain(known)
        check("telling apart again does not take my voice from me", bench.speaker(known, 0) == MeetingSegment.me && bench.speaker(known, 25) == MeetingSegment.me, "")
        bench.finish()

        // Taken for me by voice, named as somebody else, and my own line marked.
        store.saveOwnerVoice(OwnerVoice(samples: (0..<3).map { _ in VoiceSample(print: ana, seconds: 9, source: .dictation) }))
        let guest = bench.meeting([(MeetingSegment.me, .system, 0, 18, "the first of the two on this call"), second], [MeetingSegment.me: ana, "s2": ben])
        meetings.setSpeakerName(guest, speaker: MeetingSegment.me, name: "Dana")
        meetings.moveLines(guest, [store.segments(of: guest)[1].id], to: nil, name: "me")
        bench.hear(call: [(0, ana, [0..<20]), (1, ben, [25..<45])])
        await meetings.separateAgain(guest)
        check("lines I marked never go to the person who was taken for me", bench.name(guest, 0) == "Dana" && bench.name(guest, 25) == "Me", "\(bench.name(guest, 0)), \(bench.name(guest, 25))")
        bench.finish()

        // A forgotten person's few words inside a much longer voice.
        let few: Line = ("s1", .system, 0, 3, "yes that works")
        let much: Line = ("s2", .system, 5, 43, "and the second one has much more to say about all of it than the first one ever did")
        let inside = bench.meeting([few, much], ["s1": ana, "s2": ben])
        meetings.setSpeakerName(inside, speaker: "s1", name: "Priya")
        meetings.setSpeakerName(inside, speaker: "s2", name: "Chris")
        store.forgetVoices(of: [bench.person("Priya")?.id ?? ""])
        bench.hear(call: [(0, ben, [0..<45])])
        await meetings.separateAgain(inside)
        check("forgetting one person does not cost another their voice", bench.name(inside, 5) == "Chris" && bench.person("Chris")?.knowsVoice == true, "")
        bench.finish()

        // Recognized before, and not any more.
        let lost = bench.meeting([first, second], ["s1": ana, "s2": ben])
        store.updateMeeting(lost) {
            $0.details.speakerNames = ["s1": "Marek"]
            $0.details.recognized = ["s1"]
            $0.details.people = ["Marek"]
            $0.details.addedPeople = ["Marek"]
        }
        bench.hear(call: [(0, ana, [0..<20]), (1, ben, [25..<45])])
        await meetings.separateAgain(lost)
        check("somebody who is not recognized again leaves the people", bench.details(lost).people.isEmpty, "\(bench.details(lost).people)")
        bench.finish()

        // My voice, forgotten, with lines I had marked.
        let marked = bench.meeting([first, second], ["s1": mine, "s2": ben])
        meetings.mergeVoices(marked, "s1", into: MeetingSegment.me)
        store.forgetOwnerVoice()
        store.ownerForgotten = nil
        bench.hear(call: [(0, mine, [0..<20]), (1, ben, [25..<45])])
        await meetings.separateAgain(marked)
        check("nor does it learn my voice again once it was forgotten",
            bench.speaker(marked, 0) == MeetingSegment.me && store.ownerVoice.samples.isEmpty && store.meeting(marked)?.voiceSamples(MeetingSegment.me).isEmpty == true, "")
        bench.finish()
    }
}
