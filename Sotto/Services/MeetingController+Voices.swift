import Foundation

/// One correction, with what it takes to undo it: who said each line, the
/// names, and what the people involved sounded like before.
struct VoiceCorrection {
    var title: String
    fileprivate var details: Meeting.Details
    fileprivate var labels: [String: (speaker: String, echo: Bool)]
    fileprivate var people: [VocabularyTerm] = []
    fileprivate var added: Set<String> = []
    fileprivate var owner: OwnerVoice
}

/// A voice that was just named also talks, unnamed, in earlier meetings.
struct EarlierOffer: Equatable {
    struct Place: Equatable, Hashable {
        var meetingID: String
        var speaker: String
    }
    /// The meeting where the name was given.
    var meetingID: String
    var name: String
    var places: [Place]
}

extension MeetingController {
    // MARK: Telling voices apart

    /// Listens to both sources and works out who said what, by voice. When
    /// the voice models are not available the transcript stays as it was
    /// written during the call: the microphone is you, the call is them.
    func tellVoicesApart(_ id: String) async {
        guard let outcome = await decideVoices(id) else { return }
        apply(outcome, to: id)
    }

    /// Everything but the saving, so methods can be compared without changing a meeting.
    func decideVoices(_ id: String) async -> VoiceDecider.Outcome? {
        guard let meeting = store.meeting(id) else { return nil }
        let segments = store.segments(of: id)
        let words = store.words(of: id)
        var sources: [VoiceDecider.Source] = []
        for (track, file) in [(MeetingSegment.Track.mic, meeting.micFile), (.system, meeting.systemFile)] {
            let mine = segments.filter { $0.track == track }
            guard let file, !mine.isEmpty else { continue }
            if let savedSource {
                let blank = VoiceDecider.Source(track: track, voices: VoiceTrack(), segments: mine, words: words)
                if let source = await savedSource(id, blank) { sources.append(source) }
                continue
            }
            let url = Paths.meetingAudioFile(file)
            let vault = self.vault
            let voices = self.voices
            let measures = evidence != .prints
            let source = await Task.detached(priority: .userInitiated) { () -> VoiceDecider.Source? in
                guard let samples = try? AudioJournal.read(url: url, vault: vault),
                    samples.count > AudioJournal.sampleRate * 2,
                    let track = try? await voices.listen(to: samples), track.count > 0
                else { return nil }
                var source = VoiceDecider.Source(track: mine[0].track, voices: track, segments: mine, words: words)
                if measures { source.measureCadence(samples) }
                return source
            }.value
            // One source that cannot be listened to must not take the other's words with it.
            if let source { sources.append(source) }
        }
        guard !sources.isEmpty else { return nil }

        var decider = VoiceDecider()
        decider.evidence = evidence
        decider.owner = store.ownerVoice.profile
        decider.people = store.terms.filter { $0.kind == .person && $0.enabled && $0.knowsVoice }
            .map { .init(id: $0.id, name: $0.text, profile: $0.voiceProfile) }
        decider.typed = meeting.details.people
        decider.typedByOwner = meeting.details.peopleFromCalendar != true
        decider.expected = Set((meeting.details.people + usualPeople(for: meeting)).map(VocabularyText.key))
        let ready = decider
        let all = sources
        return await Task.detached(priority: .userInitiated) {
            ready.decide(all, meetingID: id, at: meeting.createdAt)
        }.value
    }

    func apply(_ outcome: VoiceDecider.Outcome, to id: String) {
        guard store.splitSegments(id, outcome.splits) else { return }
        store.relabelSegments(id, outcome.labels)
        store.updateMeeting(id) { meeting in
            meeting.details.heard = outcome.heard
            meeting.details.voices = nil
            meeting.details.meByVoice = outcome.meByVoice ? true : nil
            var sure: [String] = []
            for (key, name) in outcome.names where (meeting.details.speakerNames[key] ?? "").isEmpty {
                meeting.details.speakerNames[key] = name
                sure.append(key)
            }
            meeting.details.recognized = sure.isEmpty ? nil : sure.sorted()
            for key in sure { Self.expect(meeting.details.speakerNames[key]!, in: &meeting) }
            meeting.details.suggestions = outcome.suggestions.isEmpty ? nil : outcome.suggestions
        }
        suggestNames(id)
        teachOnlyPerson(id)
    }

    /// Adds a name to the people of a meeting, and to a title made from them.
    private static func expect(_ name: String, in meeting: inout Meeting) {
        let key = VocabularyText.key(name)
        guard !meeting.details.people.contains(where: { VocabularyText.key($0) == key }) else { return }
        meeting.details.people.append(name)
        if meeting.details.autoTitle {
            meeting.details.title = Meeting.title(with: meeting.details.people, at: meeting.createdAt)
        }
    }

    /// People from earlier meetings with the same title: likely to be there again.
    func usualPeople(for meeting: Meeting) -> [String] {
        guard !meeting.details.autoTitle, !meeting.details.title.isEmpty else { return [] }
        let title = VocabularyText.key(meeting.details.title)
        return store.meetings.filter {
            $0.id != meeting.id && !$0.details.autoTitle && VocabularyText.key($0.details.title) == title
        }.prefix(5).flatMap(\.details.people)
    }

    /// Guesses from what was said, and from who is left. Questions only.
    private func suggestNames(_ id: String) {
        guard let meeting = store.meeting(id) else { return }
        let segments = store.segments(of: id)
        let speakers = Set(segments.spoken.map(\.speaker)).subtracting([MeetingSegment.me])
        let open = speakers.filter {
            switch meeting.nameSource(for: $0) {
            case .unknown, .suggested: return true
            default: return false
            }
        }
        guard !open.isEmpty else { return }
        let named = Set(speakers.subtracting(open).map { VocabularyText.key(meeting.name(for: $0)) })
        var suggestions = meeting.details.suggestions ?? [:]
        let guessed = Set(suggestions.values.map { VocabularyText.key($0.name) })
        let own = [settings.meetingName, "me"].map(VocabularyText.key)

        let lines = Meeting.turns(segments).map { turn -> NameClues.Line in
            let end = segments.filter { turn.segments.contains($0.id) }.map(\.end).max() ?? turn.start
            return .init(speaker: turn.speaker, start: turn.start, end: end, text: turn.text)
        }
        let known = meeting.details.people + usualPeople(for: meeting)
            + store.terms.filter { $0.kind == .person && $0.enabled }.map(\.text)
        var unique: [String] = []
        for name in known where !unique.contains(where: { VocabularyText.key($0) == VocabularyText.key(name) }) {
            unique.append(name)
        }
        let said = NameClues.suggestions(
            from: lines, known: unique, unnamed: open.subtracting(suggestions.keys),
            taken: named.union(guessed).union(own), isEveryday: English.isEveryday)
        suggestions.merge(said) { first, _ in first }

        // One expected person left and one voice left.
        let spokenFor = named.union(suggestions.values.map { VocabularyText.key($0.name) })
        let waiting = meeting.details.people.filter { !spokenFor.contains(VocabularyText.key($0)) }
        let left = open.subtracting(suggestions.keys)
        if waiting.count == 1, left.count == 1, let key = left.first {
            suggestions[key] = NameSuggestion(name: waiting[0], reason: .lastOne)
        }
        for (key, turnedDown) in meeting.details.rejected ?? [:] {
            if let name = suggestions[key]?.name, turnedDown.contains(VocabularyText.key(name)) { suggestions[key] = nil }
        }
        store.updateMeeting(id) { $0.details.suggestions = suggestions.isEmpty ? nil : suggestions }
    }

    // MARK: Learning

    /// One name typed and one other voice: that voice is theirs. Not when it
    /// clearly sounds unlike what Sotto knows of that person.
    func teachOnlyPerson(_ id: String) {
        guard let meeting = store.meeting(id), meeting.details.people.count == 1, meeting.details.peopleFromCalendar != true,
            (meeting.details.speakerNames[MeetingSegment.them] ?? "").isEmpty
        else { return }
        let samples = meeting.voiceSamples(MeetingSegment.them)
        let others = Set(store.segments(of: id).spoken.map(\.speaker)).subtracting([MeetingSegment.me])
        guard others == [MeetingSegment.them], !samples.isEmpty else { return }
        teach(meeting.details.people[0], samples, meeting: id, speaker: MeetingSegment.them)
    }

    /// Remembers what a named person sounds like, on their Directory entry.
    /// Someone new is added to the Directory as a person.
    private func teach(_ name: String, _ samples: [VoiceSample], meeting: String, speaker: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let clear = samples.filter { $0.seconds >= 2 }
        guard !trimmed.isEmpty, !clear.isEmpty else { return }
        let key = VocabularyText.key(trimmed)
        var person = store.terms.first { $0.key == key }
            ?? VocabularyTerm(text: trimmed, source: .meetings, fixCase: !English.isEveryday(trimmed), kind: .person)
        guard person.kind == .person else { return }
        person.updateVoice {
            $0.add(clear.map { sample in
                var sample = sample
                sample.meetingID = meeting
                if sample.speaker?.hasPrefix(speaker + "/") != true { sample.speaker = speaker }
                return sample
            })
        }
        store.saveTerms([person])
    }

    /// Takes back what one voice of a meeting taught anyone.
    private func unlearn(meeting: String, speaker: String) {
        let changed = store.terms.compactMap { person -> VocabularyTerm? in
            guard person.kind == .person, let profile = person.profile else { return nil }
            var next = profile
            next.remove(meeting: meeting, speaker: speaker)
            guard next != profile else { return nil }
            var person = person
            person.updateVoice { $0 = next }
            return person
        }
        store.saveTerms(changed)
        var owner = store.ownerVoice
        owner.samples.removeAll { $0.meetingID == meeting && $0.speaker == speaker }
        if owner != store.ownerVoice { store.saveOwnerVoice(owner) }
    }

    // MARK: Corrections

    /// Runs a change so that it can be undone.
    private func correcting(_ id: String, _ title: String, _ change: () -> Void) {
        guard let meeting = store.meeting(id) else { return }
        let labels = store.segments(of: id).map { ($0.id, (speaker: $0.speaker, echo: $0.echo)) }
        let people = store.terms.filter { $0.kind == .person }
        var correction = VoiceCorrection(
            title: title, details: meeting.details, labels: Dictionary(labels, uniquingKeysWith: { a, _ in a }),
            owner: store.ownerVoice)
        change()
        let before = Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for person in store.terms where person.kind == .person {
            guard let old = before[person.id] else {
                correction.added.insert(person.id)
                continue
            }
            if old != person { correction.people.append(old) }
        }
        guard store.meeting(id)?.details != meeting.details
            || store.segments(of: id).contains(where: { correction.labels[$0.id]?.speaker != $0.speaker })
        else { return }
        corrections[id, default: []].append(correction)
        renameInNotes(id)
        exportMarkdown(id)
    }

    /// Puts the last correction back, including what it taught.
    func undoCorrection(_ id: String) {
        guard var stack = corrections[id], let last = stack.popLast() else { return }
        corrections[id] = stack.isEmpty ? nil : stack
        store.relabelSegments(id, last.labels)
        store.updateMeeting(id) {
            var details = last.details
            // Notes may have been written again since.
            details.notes = $0.details.notes
            details.notesModel = $0.details.notesModel
            $0.details = details
        }
        store.saveTerms(last.people.compactMap { old in
            guard var now = store.terms.first(where: { $0.id == old.id }) else { return nil }
            now.voice = old.voice
            now.voiceCount = old.voiceCount
            now.profile = old.profile
            return now
        })
        store.deleteTerms(last.added, forgettingVoices: false)
        if store.ownerVoice != last.owner { store.saveOwnerVoice(last.owner) }
        if earlierOffer?.meetingID == id { earlierOffer = nil }
        renameInNotes(id)
        exportMarkdown(id)
    }

    func isOwnName(_ name: String) -> Bool {
        let key = VocabularyText.key(name)
        return key == "me" || (!settings.meetingName.isEmpty && key == VocabularyText.key(settings.meetingName))
    }

    /// Gives a voice a name. An empty name takes it away again.
    func setSpeakerName(_ id: String, speaker: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let meeting = store.meeting(id) else { return }
        if trimmed == meeting.details.speakerNames[speaker] ?? "" {
            // The same name again confirms one Sotto had recognized.
            guard !trimmed.isEmpty, meeting.details.recognized?.contains(speaker) == true else { return }
        }
        if speaker != MeetingSegment.me, isOwnName(trimmed) { return mergeVoices(id, speaker, into: MeetingSegment.me) }
        // The same name on two voices means they are one person.
        let speakers = Set(store.segments(of: id).map(\.speaker))
        if !trimmed.isEmpty, let twin = speakers.first(where: {
            $0 != speaker && VocabularyText.key(meeting.name(for: $0)) == VocabularyText.key(trimmed)
        }), case .given = meeting.nameSource(for: twin) {
            return mergeVoices(id, speaker, into: twin)
        }
        correcting(id, trimmed.isEmpty ? "Name removed" : "Named \(trimmed)") {
            unlearn(meeting: id, speaker: speaker)
            store.updateMeeting(id) {
                $0.details.speakerNames[speaker] = trimmed.isEmpty ? nil : trimmed
                $0.details.recognized?.removeAll { $0 == speaker }
                $0.details.suggestions?[speaker] = nil
                if !trimmed.isEmpty { Self.expect(trimmed, in: &$0) }
            }
            if !trimmed.isEmpty { teach(trimmed, meeting.voiceSamples(speaker), meeting: id, speaker: speaker) }
        }
        if !trimmed.isEmpty { offerEarlier(trimmed, from: id, samples: meeting.voiceSamples(speaker)) }
    }

    func acceptSuggestion(_ id: String, speaker: String) {
        guard let name = store.meeting(id)?.details.suggestions?[speaker]?.name else { return }
        setSpeakerName(id, speaker: speaker, name: name)
    }

    func rejectSuggestion(_ id: String, speaker: String) {
        guard let name = store.meeting(id)?.details.suggestions?[speaker]?.name else { return }
        correcting(id, "Not \(name)") {
            store.updateMeeting(id) {
                $0.details.suggestions?[speaker] = nil
                $0.details.rejected = ($0.details.rejected ?? [:]).merging([speaker: [VocabularyText.key(name)]]) { $0 + $1 }
            }
        }
    }

    /// A speaker key nobody in the meeting has yet.
    private func freshKey(_ id: String) -> String {
        let used = Set(store.segments(of: id).map(\.speaker)).union(store.meeting(id)?.details.speakerNames.keys.map { $0 } ?? [])
        var number = 1
        while used.contains("s\(number)") { number += 1 }
        return "s\(number)"
    }

    /// Changes who said some lines. `speaker` nil means someone new, called `name`.
    func moveLines(_ id: String, _ lines: [String], to speaker: String?, name: String = "") {
        let segments = store.segments(of: id).filter { lines.contains($0.id) }
        guard let first = segments.first else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key: String
        if let speaker {
            key = speaker
        } else if isOwnName(trimmed) {
            key = MeetingSegment.me
        } else {
            key = freshKey(id)
        }
        guard segments.contains(where: { $0.speaker != key }) else { return }
        correcting(id, "Line moved") {
            var changes: [String: (speaker: String, echo: Bool)] = [:]
            for segment in segments { changes[segment.id] = (key, segment.echo) }
            store.relabelSegments(id, changes)
            if speaker == nil, key != MeetingSegment.me, !trimmed.isEmpty {
                store.updateMeeting(id) {
                    $0.details.speakerNames[key] = trimmed
                    Self.expect(trimmed, in: &$0)
                }
            }
        }
        // With the audio still there, the line itself teaches what they sound like.
        let person = store.meeting(id)?.details.speakerNames[key]
        let known = store.meeting(id)?.details.recognized?.contains(key) != true
        if let person, known, first.end - first.start >= 2 {
            Task { await teachLine(id, first, key: key, name: person) }
        }
    }

    private func teachLine(_ id: String, _ segment: MeetingSegment, key: String, name: String) async {
        guard let meeting = store.meeting(id),
            let file = segment.track == .mic ? meeting.micFile : meeting.systemFile
        else { return }
        let url = Paths.meetingAudioFile(file)
        let vault = self.vault
        let voices = self.voices
        let print = await Task.detached(priority: .utility) { () -> VoiceTrack.Print? in
            guard let samples = try? AudioJournal.read(url: url, vault: vault) else { return nil }
            return try? await voices.prints(samples, spans: [segment.start..<min(segment.end, segment.start + 10)]).first
        }.value
        // Only if the correction still stands.
        guard let print, store.meeting(id)?.details.speakerNames[key] == name,
            store.segments(of: id).first(where: { $0.id == segment.id })?.speaker == key
        else { return }
        let sample = VoiceSample(
            print: print.vector, seconds: print.seconds, source: segment.track == .mic ? .microphone : .call,
            heardAt: meeting.createdAt, meetingID: id, speaker: "\(key)/\(segment.id)")
        teach(name, [sample], meeting: id, speaker: key)
    }

    /// Two voices are one person: everything the first said becomes the second's.
    func mergeVoices(_ id: String, _ speaker: String, into target: String) {
        guard speaker != target, let meeting = store.meeting(id) else { return }
        correcting(id, "Voices merged") {
            var changes: [String: (speaker: String, echo: Bool)] = [:]
            for segment in store.segments(of: id) where segment.speaker == speaker { changes[segment.id] = (target, segment.echo) }
            store.relabelSegments(id, changes)
            unlearn(meeting: id, speaker: speaker)
            unlearn(meeting: id, speaker: target)
            let moved = (meeting.voiceSamples(target) + meeting.voiceSamples(speaker)).map { sample in
                var sample = sample
                sample.speaker = target
                return sample
            }
            // The better hearing of each source stays.
            let best = Dictionary(grouping: moved, by: \.source).compactMap { $0.value.max { $0.seconds < $1.seconds } }
                .sorted { $0.source.rawValue < $1.source.rawValue }
            store.updateMeeting(id) {
                var heard = $0.details.heard ?? [:]
                heard[speaker] = nil
                heard[target] = best.isEmpty ? nil : HeardVoice(samples: best)
                $0.details.heard = heard
                $0.details.voices?[speaker] = nil
                $0.details.voices?[target] = nil
                // A name the user gave wins over one Sotto worked out.
                let old = $0.details.speakerNames[speaker]
                let oldGiven = old != nil && $0.details.recognized?.contains(speaker) != true
                if target != MeetingSegment.me,
                    ($0.details.speakerNames[target] ?? "").isEmpty
                        || (oldGiven && $0.details.recognized?.contains(target) == true)
                {
                    $0.details.speakerNames[target] = old
                    if oldGiven { $0.details.recognized?.removeAll { $0 == target } }
                }
                $0.details.speakerNames[speaker] = nil
                $0.details.recognized?.removeAll { $0 == speaker }
                $0.details.suggestions?[speaker] = nil
                if $0.details.speakerNames[target] != nil { $0.details.suggestions?[target] = nil }
            }
            if target == MeetingSegment.me {
                var owner = store.ownerVoice
                for sample in best where sample.seconds >= 2 { owner.add(sample) }
                store.saveOwnerVoice(owner)
            } else if let now = store.meeting(id), let name = now.details.speakerNames[target],
                now.details.recognized?.contains(target) != true
            {
                teach(name, best, meeting: id, speaker: target)
            }
        }
    }

    // MARK: Earlier meetings

    /// Looks for the same voice, still without a name, in earlier meetings.
    /// Only their stored prints are compared: the audio is usually gone, and
    /// who said which line there does not change.
    private func offerEarlier(_ name: String, from id: String, samples: [VoiceSample]) {
        earlierOffer = nil
        guard !samples.isEmpty else { return }
        let person = VoiceDecider.Person(id: name, name: name, profile: VoiceProfile(samples: samples))
        var decider = VoiceDecider()
        decider.people = [person]
        decider.owner = store.ownerVoice.profile
        var places: [EarlierOffer.Place] = []
        for meeting in store.meetings where meeting.id != id && meeting.status == .done && !meeting.unreadable {
            var open: [String: [VoiceSample]] = [:]
            for key in meeting.voiceKeys where key != MeetingSegment.me {
                switch meeting.nameSource(for: key) {
                case .unknown, .suggested: open[key] = meeting.voiceSamples(key)
                default: break
                }
            }
            guard !open.isEmpty, let key = decider.match(open).sure.keys.first,
                meeting.details.rejected?[key]?.contains(VocabularyText.key(name)) != true
            else { continue }
            places.append(.init(meetingID: meeting.id, speaker: key))
        }
        if !places.isEmpty { earlierOffer = EarlierOffer(meetingID: id, name: name, places: places) }
    }

    /// Names the voice in the earlier meetings that were offered. It is shown
    /// as recognized there, and teaches nothing: nobody checked it.
    func acceptEarlier() {
        guard let offer = earlierOffer else { return }
        earlierOffer = nil
        for place in offer.places {
            correcting(place.meetingID, "Named \(offer.name)") {
                store.updateMeeting(place.meetingID) {
                    $0.details.speakerNames[place.speaker] = offer.name
                    $0.details.recognized = Array(Set(($0.details.recognized ?? []) + [place.speaker])).sorted()
                    $0.details.suggestions?[place.speaker] = nil
                    Self.expect(offer.name, in: &$0)
                }
            }
        }
        backups.scheduleSoon()
    }

    // MARK: Again

    /// True while the recording of a finished meeting is still on this Mac.
    func canSeparateAgain(_ meeting: Meeting) -> Bool {
        meeting.status == .done && working[meeting.id] == nil
            && [meeting.micFile, meeting.systemFile].compactMap { $0 }
                .contains { FileManager.default.fileExists(atPath: Paths.meetingAudioFile($0).path) }
    }

    /// Tells the voices apart again from the kept recording. Names the user
    /// gave are carried over to the voice that says most of the same words.
    func separateAgain(_ id: String) async {
        guard let meeting = store.meeting(id), canSeparateAgain(meeting) else { return }
        setWorking(id, "Telling voices apart")
        defer { setWorking(id, nil) }
        guard let outcome = await decideVoices(id), let now = store.meeting(id) else { return }

        var given: [String: String] = [:]
        for segment in store.segments(of: id) {
            guard let name = now.details.speakerNames[segment.speaker], !name.isEmpty,
                now.details.recognized?.contains(segment.speaker) != true
            else { continue }
            for piece in outcome.splits[segment.id]?.map(\.segment.id) ?? [segment.id] { given[piece] = name }
        }
        for key in now.voiceKeys { unlearn(meeting: id, speaker: key) }
        corrections[id] = nil
        store.updateMeeting(id) {
            $0.details.speakerNames = [:]
            $0.details.recognized = nil
            $0.details.suggestions = nil
        }
        apply(outcome, to: id)
        var votes: [String: [String: Int]] = [:]
        for segment in store.segments(of: id).spoken {
            votes[segment.speaker, default: [:]][given[segment.id] ?? "", default: 0] += segment.text.wordCount
        }
        for (key, names) in votes {
            guard let best = names.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), !best.key.isEmpty,
                best.value * 10 >= names.values.reduce(0, +) * 6
            else { continue }
            store.updateMeeting(id) {
                $0.details.speakerNames[key] = best.key
                $0.details.recognized?.removeAll { $0 == key }
                $0.details.suggestions?[key] = nil
            }
            if let samples = store.meeting(id)?.voiceSamples(key) { teach(best.key, samples, meeting: id, speaker: key) }
        }
        renameInNotes(id)
        exportMarkdown(id)
        backups.scheduleSoon()
    }
}
