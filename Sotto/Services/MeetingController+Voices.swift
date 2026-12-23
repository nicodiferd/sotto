import Foundation

/// One correction, with what it takes to undo it: who said each line, the
/// names, and what this meeting had taught before. What other meetings or
/// dictations teach in the meantime is left alone.
struct VoiceCorrection {
    var title: String
    fileprivate var details: Meeting.Details
    fileprivate var labels: [String: (speaker: String, echo: Bool)]
    /// People the correction added to the meeting's list.
    fileprivate var addedPeople: [String] = []
    /// People it took off that list again.
    fileprivate var removedPeople: [String] = []
    /// This meeting's hearings in each person's profile, by Directory id.
    fileprivate var taught: [String: [VoiceSample]]
    /// People the correction added to the Directory.
    fileprivate var added: Set<String> = []
    /// Directory terms it turned into people.
    fileprivate var madePeople: Set<String> = []
    /// False when the notes and the Markdown copy were left alone, so undo leaves them too.
    fileprivate var refresh = true
    fileprivate var owner: [VoiceSample]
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
    /// The name this one corrects, where Sotto had spread it.
    var replacing: String?
}

extension MeetingController {
    // MARK: Telling voices apart

    /// Listens to both sources and works out who said what, by voice. When
    /// the voice models are not available the transcript stays as it was
    /// written during the call: the microphone is you, the call is them.
    func tellVoicesApart(_ id: String) async {
        keepLiveNames(id)
        let outcome = await decideVoices(id)
        if let outcome { apply(outcome, to: id) }
        useLiveNames(id)
    }

    /// Everything but the saving, so methods can be compared without changing a meeting.
    func decideVoices(_ id: String) async -> VoiceDecider.Outcome? {
        guard let meeting = store.meeting(id) else { return nil }
        let segments = store.segments(of: id)
        let words = store.words(of: id)
        // What was already heard during the call does not need hearing again.
        let live = await finishLiveNames(id)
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
            if let track = live?[track], !measures {
                if track.count > 0 { sources.append(.init(track: mine[0].track, voices: track, segments: mine, words: words)) }
                continue
            }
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

        let ready = decider(for: meeting)
        let all = sources
        return await Task.detached(priority: .userInitiated) {
            ready.decide(all, meetingID: id, at: meeting.createdAt)
        }.value
    }

    /// The rules, with everything known about who may be in this meeting.
    func decider(for meeting: Meeting) -> VoiceDecider {
        var decider = VoiceDecider()
        decider.evidence = evidence
        decider.tuning = tuning
        decider.owner = store.ownerVoice.profile
        decider.ownerHint = store.ownerVoice.hint
        decider.noneIsMe = meeting.details.noneIsMe == true
        decider.people = store.terms.filter { $0.kind == .person && $0.enabled && $0.knowsVoice }
            .map { .init(id: $0.id, name: $0.text, profile: $0.voiceProfile) }
        // Someone typed by a name they had before counts under the name they have now.
        let book = self.book
        decider.typed = meeting.typedPeople.map { book.person(named: $0)?.name ?? $0 }
        decider.expected = Set((meeting.details.people + usualPeople(for: meeting)).flatMap { [$0, book.person(named: $0)?.name ?? $0] }.map(VocabularyText.key))
        decider.named = (meeting.details.liveNames ?? []).map(\.spots)
        return decider
    }

    /// Which names are one person, by the Directory.
    var book: PeopleBook { PeopleBook(terms: store.terms, ownName: settings.meetingName) }

    /// `forgotten` are names whose voice must not come back with this.
    func apply(_ outcome: VoiceDecider.Outcome, to id: String, forgotten: Set<String> = [], owner: Bool = false) {
        guard store.splitSegments(id, outcome.splits) else { return }
        // The voices are new, so an older correction has nothing left to go back to.
        corrections[id] = nil
        if earlierOffer?.meetingID == id || earlierOffer?.places.contains(where: { $0.meetingID == id }) == true {
            earlierOffer = nil
        }
        store.relabelSegments(id, outcome.labels)
        store.updateMeeting(id) { meeting in
            meeting.details.heard = outcome.heard
            meeting.details.voices = nil
            meeting.details.unsure = outcome.unsure.isEmpty ? nil : outcome.unsure.sorted()
            meeting.details.meByVoice = outcome.meByVoice ? true : nil
            meeting.details.askMe = outcome.askMe.isEmpty ? nil : outcome.askMe
            meeting.details.likelyMe = outcome.likelyMe
            var sure: [String] = []
            for (key, name) in outcome.names where (meeting.details.speakerNames[key] ?? "").isEmpty
                && meeting.details.rejected?[key]?.contains(VocabularyText.key(name)) != true
            {
                meeting.details.speakerNames[key] = name
                sure.append(key)
            }
            meeting.details.recognized = sure.isEmpty ? nil : sure.sorted()
            for key in sure { expect(meeting.details.speakerNames[key]!, in: &meeting) }
            meeting.details.suggestions = outcome.suggestions.isEmpty ? nil : outcome.suggestions
        }
        // Forgotten while the voices were being told apart, or before that.
        if let began = store.meeting(id)?.createdAt {
            let noted = Set(store.meeting(id)?.details.forgottenNames ?? [])
            store.dropPrints(id, of: forgotten.union(store.forgotten(since: began)).union(noted.subtracting([MeetingSegment.me])))
            if owner || noted.contains(MeetingSegment.me) || store.ownerForgotten.map({ $0 >= began }) == true { store.dropOwnerPrints(id) }
        }
        suggestNames(id)
        teachOnlyPerson(id)
    }

    /// Adds a name to the people of a meeting, and to a title made from them.
    private func expect(_ name: String, in meeting: inout Meeting) {
        let book = self.book
        let carried = Set(meeting.details.speakerNames.values.map(VocabularyText.key))
        // Listed under a misheard spelling is listed too, unless that is somebody else here.
        guard !meeting.details.people.contains(where: { samePerson($0, name) || (book.same($0, name) && !carried.contains(VocabularyText.key($0))) })
        else { return }
        meeting.details.people.append(name)
        meeting.details.addedPeople = (meeting.details.addedPeople ?? []) + [name]
        if meeting.details.autoTitle {
            meeting.details.title = Meeting.title(with: meeting.details.people, at: meeting.createdAt)
        }
    }

    /// Takes a name off the list again when no voice carries it any more.
    /// Only one Sotto put there: a typed one stays, and meetings from before
    /// the list kept track cannot tell the two apart.
    private func unexpect(_ name: String, in meeting: inout Meeting) {
        let key = VocabularyText.key(name)
        guard !meeting.details.speakerNames.values.contains(where: { samePerson($0, name) }),
            meeting.details.addedPeople?.contains(where: { VocabularyText.key($0) == key }) == true
        else { return }
        meeting.details.people.removeAll { VocabularyText.key($0) == key }
        meeting.details.addedPeople?.removeAll { VocabularyText.key($0) == key }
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
        let book = self.book
        let namedPeople = speakers.subtracting(open).map { meeting.name(for: $0) }
        let named = Set(namedPeople.map(VocabularyText.key))
        var suggestions = meeting.details.suggestions ?? [:]
        let guessed = Set(suggestions.values.map { VocabularyText.key($0.name) })
        let own = [settings.meetingName, "me"].map(VocabularyText.key)

        let ends = Dictionary(segments.map { ($0.id, $0.end) }, uniquingKeysWith: max)
        let lines = Meeting.turns(meeting.marked(segments)).map { turn -> NameClues.Line in
            let end = turn.segments.compactMap { ends[$0] }.max() ?? turn.start
            return .init(speaker: turn.speaker, start: turn.start, end: end, text: turn.text)
        }
        let known = meeting.details.people + usualPeople(for: meeting)
            + store.terms.filter { $0.kind == .person && $0.enabled }.map(\.text)
        var unique: [String] = []
        for name in known where !(unique + namedPeople).contains(where: { book.same($0, name) }) {
            unique.append(name)
        }
        let said = NameClues.suggestions(
            from: lines, known: unique, unnamed: open.subtracting(suggestions.keys),
            taken: named.union(guessed).union(own), isEveryday: English.isEveryday)
        suggestions.merge(said) { first, _ in first }

        // One expected person left and one voice left.
        let spokenFor = namedPeople + suggestions.values.map(\.name)
        let waiting = meeting.details.people.filter { name in !spokenFor.contains { book.same($0, name) } }
        let left = open.subtracting(suggestions.keys)
        // "Ana Lopez" from the calendar is most likely the Ana who has a voice already.
        func first(_ name: String) -> String? { SearchText.tokens(name).first?.text }
        if waiting.count == 1, left.count == 1, let key = left.first, !spokenFor.contains(where: { first($0) == first(waiting[0]) }) {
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
        guard let meeting = store.meeting(id), (meeting.details.speakerNames[MeetingSegment.them] ?? "").isEmpty else { return }
        // Whoever was typed before does not keep this voice.
        unlearn(meeting: id, speaker: MeetingSegment.them)
        let samples = meeting.voiceSamples(MeetingSegment.them)
        let others = Set(store.segments(of: id).spoken.map(\.speaker)).subtracting([MeetingSegment.me])
        guard let name = meeting.onlyTypedPerson, others == [MeetingSegment.them], !samples.isEmpty else { return }
        if let person = knownPerson(name),
            let score = VoiceDecider.printScore(samples, person.voiceProfile), score < VoiceDecider.Tuning().different
        {
            return
        }
        teach(name, samples, meeting: id, speaker: MeetingSegment.them)
    }

    /// The Directory entry of a person. Someone renamed there is still the same person.
    private func knownPerson(_ name: String) -> VocabularyTerm? {
        let key = VocabularyText.key(name)
        let people = store.terms.filter { $0.kind == .person }
        if let found = people.first(where: { $0.key == key }) { return found }
        let former = people.filter { $0.formerNames?.contains { VocabularyText.key($0) == key } ?? false }
        return former.count == 1 ? former[0] : nil
    }

    /// Whether two names are one person when names are given or taken away. A
    /// former name counts; a misheard spelling does not: "Dina" is also
    /// somebody's name, and joining two people on it would lose one.
    private func samePerson(_ one: String, _ two: String) -> Bool {
        if VocabularyText.key(one) == VocabularyText.key(two) { return true }
        guard let one = knownPerson(one), let two = knownPerson(two) else { return false }
        return one.id == two.id
    }

    /// Remembers what a named person sounds like, on their Directory entry.
    /// Someone new is added to the Directory as a person. A plain term with
    /// that name becomes one: the user just gave it to a voice.
    private func teach(_ name: String, _ samples: [VoiceSample], meeting: String, speaker: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let clear = samples.filter { $0.seconds >= 2 }
        guard !trimmed.isEmpty, !clear.isEmpty else { return }
        let key = VocabularyText.key(trimmed)
        var person = knownPerson(trimmed) ?? store.terms.first { $0.key == key && $0.kind == .term }
            ?? VocabularyTerm(text: trimmed, source: .meetings, fixCase: !English.isEveryday(trimmed), kind: .person)
        person.kind = .person
        store.forgotten[key] = nil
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

    /// This meeting's part of every profile.
    private func taught(by id: String) -> [String: [VoiceSample]] {
        store.terms.reduce(into: [:]) { out, person in
            let mine = person.profile?.samples.filter { $0.meetingID == id } ?? []
            if !mine.isEmpty { out[person.id] = mine }
        }
    }

    /// Runs a change so that it can be undone.
    private func correcting(_ id: String, _ title: String, refresh: Bool = true, _ change: () -> Void) {
        recognizeExport(id)
        guard let meeting = store.meeting(id) else { return }
        let labels = store.segments(of: id).map { ($0.id, (speaker: $0.speaker, echo: $0.echo)) }
        let known = Set(store.terms.map(\.id))
        let plain = Set(store.terms.filter { $0.kind == .term }.map(\.id))
        var correction = VoiceCorrection(
            title: title, details: meeting.details, labels: Dictionary(labels, uniquingKeysWith: { a, _ in a }),
            taught: taught(by: id), owner: store.ownerVoice.samples.filter { $0.meetingID == id })
        change()
        guard let now = store.meeting(id),
            now.details != meeting.details
                || store.segments(of: id).contains(where: { correction.labels[$0.id]?.speaker != $0.speaker })
        else { return }
        // What was offered for earlier meetings goes with the name.
        if let offer = earlierOffer, offer.meetingID == id, !now.details.speakerNames.values.contains(offer.name) { earlierOffer = nil }
        correction.added = Set(store.terms.map(\.id)).subtracting(known)
        correction.madePeople = plain.intersection(store.terms.filter { $0.kind == .person }.map(\.id))
        correction.refresh = refresh
        correction.addedPeople = now.details.people.filter { !meeting.details.people.contains($0) }
        correction.removedPeople = meeting.details.people.filter { !now.details.people.contains($0) }
        corrections[id, default: []].append(correction)
        // From here on every name says how it got there. See `markLeftover`.
        if now.details.heard == nil, now.details.voices != nil { store.updateMeeting(id) { $0.details.heard = [:] } }
        guard refresh else { return }
        renameInNotes(id)
        exportMarkdown(id)
    }

    /// Puts the last correction back, including what it taught.
    func undoCorrection(_ id: String) {
        guard var stack = corrections[id], let last = stack.popLast() else { return }
        corrections[id] = stack.isEmpty ? nil : stack
        recognizeExport(id)
        store.relabelSegments(id, last.labels)
        store.updateMeeting(id) {
            // Only what is about voices: a title or notes written since stay.
            $0.details.speakerNames = last.details.speakerNames
            $0.details.recognized = last.details.recognized
            $0.details.suggestions = last.details.suggestions
            $0.details.rejected = last.details.rejected
            $0.details.heard = last.details.heard
            $0.details.voices = last.details.voices
            $0.details.lostVoices = last.details.lostVoices
            $0.details.meByVoice = last.details.meByVoice
            $0.details.markedMine = last.details.markedMine
            $0.details.pickedMine = last.details.pickedMine
            $0.details.unsure = last.details.unsure
            $0.details.askMe = last.details.askMe
            $0.details.noneIsMe = last.details.noneIsMe
            // Ticks made since stay. The ones from before go back to their voice.
            $0.details.done = $0.details.done?.map { tick in
                guard let old = last.details.done?.first(where: { $0.text == tick.text && $0.at == tick.at }) else { return tick }
                var tick = tick
                tick.speaker = old.speaker
                return tick
            }
            $0.details.people.removeAll { last.addedPeople.contains($0) }
            $0.details.addedPeople?.removeAll { last.addedPeople.contains($0) }
            for name in last.removedPeople where !$0.details.people.contains(name) {
                $0.details.people.append(name)
                if last.details.addedPeople?.contains(name) == true { $0.details.addedPeople = ($0.details.addedPeople ?? []) + [name] }
            }
            if $0.details.autoTitle { $0.details.title = Meeting.title(with: $0.details.people, at: $0.createdAt) }
        }
        // Everything this meeting taught goes back to what it was, also a line
        // that was still being listened to when the correction was made.
        store.saveTerms(store.terms.compactMap { person in
            guard person.kind == .person else { return nil }
            let before = last.taught[person.id] ?? []
            let now = person.profile?.samples.filter { $0.meetingID == id } ?? []
            guard before != now else { return nil }
            var person = person
            person.updateVoice { $0.samples = $0.samples.filter { $0.meetingID != id } + before }
            return person
        })
        store.saveTerms(store.terms.filter { last.madePeople.contains($0.id) && $0.kind == .person && !$0.knowsVoice }.map { term in
            var term = term
            term.kind = .term
            return term
        })
        // Someone the correction added goes again, unless they were used since.
        store.deleteTerms(
            Set(store.terms.filter {
                last.added.contains($0.id) && !$0.knowsVoice && $0.aliases.isEmpty && $0.note.isEmpty && $0.source == .meetings
            }.map(\.id)), forgettingVoices: false)
        var owner = store.ownerVoice
        owner.samples = owner.samples.filter { $0.meetingID != id } + last.owner
        if owner != store.ownerVoice { store.saveOwnerVoice(owner) }
        if earlierOffer?.meetingID == id { earlierOffer = nil }
        guard last.refresh else { return }
        renameInNotes(id)
        exportMarkdown(id)
    }

    /// True once a meeting's voices are settled and can be corrected.
    func canCorrect(_ meeting: Meeting) -> Bool {
        meeting.status == .done && !separating.contains(meeting.id)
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
        if isOwnName(trimmed) {
            guard speaker == MeetingSegment.me else { return mergeVoices(id, speaker, into: MeetingSegment.me) }
            // The user's own name on their own voice confirms it.
            return confirmOwnVoice(id)
        }
        // The same name on two voices means they are one person.
        let speakers = Set(store.segments(of: id).map(\.speaker))
        if !trimmed.isEmpty, let twin = speakers.sorted().first(where: {
            guard $0 != speaker, samePerson(meeting.name(for: $0), trimmed), case .given = meeting.nameSource(for: $0) else { return false }
            return true
        }) {
            return mergeVoices(id, speaker, into: twin)
        }
        let wasRecognized = meeting.details.recognized?.contains(speaker) == true
        let old = meeting.details.speakerNames[speaker]
        correcting(id, trimmed.isEmpty ? "Name removed" : "Named \(trimmed)") {
            unlearn(meeting: id, speaker: speaker)
            if speaker == MeetingSegment.me, !trimmed.isEmpty { unmarkMine(id, speaker) }
            if !trimmed.isEmpty { clearTwins(id, of: speaker, called: trimmed) }
            store.updateMeeting(id) {
                $0.details.speakerNames[speaker] = trimmed.isEmpty ? nil : trimmed
                $0.details.recognized?.removeAll { $0 == speaker }
                $0.details.suggestions?[speaker] = nil
                // Taking a recognized name away says that it was wrong.
                if trimmed.isEmpty, wasRecognized, let old {
                    $0.details.rejected = ($0.details.rejected ?? [:]).merging([speaker: [VocabularyText.key(old)]]) { $0 + $1 }
                }
                // A person who was only on the list because of the old name leaves it.
                if let old { unexpect(old, in: &$0) }
                if !trimmed.isEmpty { expect(trimmed, in: &$0) }
            }
            if !trimmed.isEmpty { teach(trimmed, meeting.voiceSamples(speaker), meeting: id, speaker: speaker) }
        }
        if !trimmed.isEmpty { offerEarlier(trimmed, replacing: old, from: id, samples: meeting.voiceSamples(speaker)) }
    }

    /// Lines that turn out to be someone else's are no longer marked as the user's.
    private func unmarkMine(_ id: String, _ speaker: String) {
        let lines = Set(store.segments(of: id).filter { $0.speaker == speaker }.map(\.id))
        store.updateMeeting(id) {
            let left = ($0.details.markedMine ?? []).filter { !lines.contains($0) }
            $0.details.markedMine = left.isEmpty ? nil : left
            let picked = ($0.details.pickedMine ?? []).filter { !lines.contains($0) }
            $0.details.pickedMine = picked.isEmpty ? nil : picked
        }
    }

    /// The user gives a name that Sotto had put on another voice. That voice
    /// already was somebody else by how it sounds, so it loses the name.
    private func clearTwins(_ id: String, of speaker: String, called name: String) {
        store.updateMeeting(id) {
            for twin in $0.details.recognized ?? [] where twin != speaker {
                guard let theirs = $0.details.speakerNames[twin], samePerson(theirs, name) else { continue }
                let key = VocabularyText.key(theirs)
                $0.details.speakerNames[twin] = nil
                $0.details.recognized?.removeAll { $0 == twin }
                $0.details.rejected = ($0.details.rejected ?? [:]).merging([twin: [key]]) { $0 + $1 }
            }
        }
    }

    private func sameSound(_ meeting: Meeting, _ one: String, _ two: String) -> Bool {
        guard let score = VoiceDecider.printScore(meeting.voiceSamples(one), VoiceProfile(samples: meeting.voiceSamples(two))) else { return false }
        return score >= tuning.sameAcross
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

    /// A speaker key nobody in the meeting has yet, nor had: a voice that
    /// lost all its lines still has a print and answers under its key.
    func freshKey(_ id: String) -> String {
        var used = Set(store.segments(of: id).map(\.speaker))
        if let meeting = store.meeting(id) {
            used.formUnion(meeting.voiceKeys)
            used.formUnion(meeting.details.speakerNames.keys)
            used.formUnion(meeting.details.lostVoices ?? [])
            used.formUnion(meeting.details.suggestions?.keys.map { $0 } ?? [])
            used.formUnion(meeting.details.rejected?.keys.map { $0 } ?? [])
        }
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
        // Whoever was first taken for the user, and then named, keeps the lines but not the place.
        let taken = !(store.meeting(id)?.details.speakerNames[MeetingSegment.me] ?? "").isEmpty
        let makesRoom = taken && speaker == nil && key == MeetingSegment.me
        let isMine = key == MeetingSegment.me && (makesRoom || !taken)
        // Saying that a doubtful line is where it belongs settles it.
        let doubted = Set(store.meeting(id)?.details.unsure ?? []).intersection(lines)
        guard makesRoom || !doubted.isEmpty || segments.contains(where: { $0.speaker != key }) else { return }
        correcting(id, "Line moved") {
            if makesRoom { moveVoice(id, MeetingSegment.me, to: freshKey(id)) }
            let segments = store.segments(of: id).filter { lines.contains($0.id) }
            var changes: [String: (speaker: String, echo: Bool)] = [:]
            for segment in segments { changes[segment.id] = (key, segment.echo) }
            store.relabelSegments(id, changes)
            // What these lines taught about someone else no longer holds.
            for segment in segments { unlearn(meeting: id, speaker: "\(segment.speaker)/\(segment.id)") }
            store.updateMeeting(id) {
                var mine = Set($0.details.markedMine ?? [])
                if isMine { mine.formUnion(lines) } else { mine.subtract(lines) }
                $0.details.markedMine = mine.isEmpty ? nil : mine.sorted()
                var picked = Set($0.details.pickedMine ?? [])
                if isMine { picked.formUnion(lines) } else { picked.subtract(lines) }
                $0.details.pickedMine = picked.isEmpty ? nil : picked.sorted()
                let unsure = $0.details.unsure?.filter { !doubted.contains($0) } ?? []
                $0.details.unsure = unsure.isEmpty ? nil : unsure
            }
            if speaker == nil, key != MeetingSegment.me, !trimmed.isEmpty {
                store.updateMeeting(id) {
                    $0.details.speakerNames[key] = trimmed
                    expect(trimmed, in: &$0)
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
        let forgets = store.forgets
        let print = await Task.detached(priority: .utility) { () -> VoiceTrack.Print? in
            // Only the line itself, however long the recording is.
            guard let samples = try? AudioJournal.read(url: url, vault: vault, seconds: segment.start..<min(segment.end, segment.start + 10)) else { return nil }
            return try? await voices.prints(samples, spans: [0..<Double(samples.count) / Double(AudioJournal.sampleRate)]).first
        }.value
        // Only if the correction still stands.
        guard let print, store.forgets == forgets, store.meeting(id)?.details.speakerNames[key] == name,
            store.segments(of: id).first(where: { $0.id == segment.id })?.speaker == key
        else { return }
        let sample = VoiceSample(
            print: print.vector, seconds: print.seconds, source: segment.track == .mic ? .microphone : .call,
            heardAt: meeting.createdAt, meetingID: id, speaker: "\(key)/\(segment.id)")
        teach(name, [sample], meeting: id, speaker: key)
    }

    /// Two voices are one person: everything the first said becomes the second's.
    /// `isAnswer` is false when an earlier answer is only being carried over.
    func mergeVoices(_ id: String, _ speaker: String, into target: String, isAnswer: Bool = true) {
        guard speaker != target, store.meeting(id) != nil else { return }
        correcting(id, target == MeetingSegment.me ? "Your voice" : "Voices merged") {
            // The name typed for the only other voice was never written down for
            // it, and has to count like any name the user gave.
            if let meeting = store.meeting(id), let typed = meeting.onlyTypedPerson, [speaker, target].contains(MeetingSegment.them),
                (meeting.details.speakerNames[MeetingSegment.them] ?? "").isEmpty
            {
                store.updateMeeting(id) { $0.details.speakerNames[MeetingSegment.them] = typed }
            }
            if speaker == MeetingSegment.me { unmarkMine(id, speaker) }
            // What the picked voice sounds like, before it is mixed with anything.
            let picked = store.meeting(id)?.voiceSamples(speaker) ?? []
            // Carried over, it says nothing against a voice Sotto knows to be the user's.
            let known = store.meeting(id).map { $0.details.meByVoice == true && ($0.details.speakerNames[MeetingSegment.me] ?? "").isEmpty } == true
            if target == MeetingSegment.me, isAnswer || !known { giveWay(id, to: speaker, isAnswer: isAnswer) }
            // A voice picked before stays taught when this one is more of the same person.
            let stays = store.segments(of: id).contains { $0.speaker == MeetingSegment.me }
            let earlier = stays ? store.ownerVoice.samples.filter { $0.meetingID == id && $0.confirmed == true } : []
            guard let meeting = store.meeting(id) else { return }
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
                // A meeting nobody listened to yet stays one.
                if !heard.isEmpty || $0.details.voices != nil { $0.details.heard = heard }
                // Forgotten stays forgotten under the new key.
                if $0.details.lostVoices?.contains(speaker) == true, best.isEmpty { $0.details.lostVoices?.append(target) }
                $0.details.voices?[speaker] = nil
                $0.details.voices?[target] = nil
                $0.details.done = Self.moved($0.details.done, [speaker: target])
                // A name the user gave wins over one Sotto worked out.
                let old = $0.details.speakerNames[speaker]
                let oldGiven = old != nil && $0.details.recognized?.contains(speaker) != true
                let replaced = $0.details.speakerNames[target]
                if target != MeetingSegment.me,
                    ($0.details.speakerNames[target] ?? "").isEmpty
                        || (oldGiven && $0.details.recognized?.contains(target) == true)
                {
                    $0.details.speakerNames[target] = old
                    $0.details.recognized?.removeAll { $0 == target }
                    // A guess stays one: that two voices are one person says nothing about the name.
                    if old != nil, !oldGiven { $0.details.recognized = (($0.details.recognized ?? []) + [target]).sorted() }
                }
                $0.details.speakerNames[speaker] = nil
                $0.details.recognized?.removeAll { $0 == speaker }
                $0.details.suggestions?[speaker] = nil
                if $0.details.speakerNames[target] != nil { $0.details.suggestions?[target] = nil }
                for gone in [old, replaced].compactMap({ $0 }) { unexpect(gone, in: &$0) }
            }
            if target == MeetingSegment.me {
                store.updateMeeting(id) {
                    // The answer was about the voice, not about what only may be in it.
                    let sure = Set(changes.keys).subtracting($0.details.unsure ?? [])
                    $0.details.markedMine = sure.union($0.details.markedMine ?? []).sorted()
                    $0.details.askMe = nil
                    $0.details.noneIsMe = nil
                }
                var owner = store.ownerVoice
                let clearest = Dictionary(grouping: earlier + picked, by: \.source).compactMap { $0.value.max { $0.seconds < $1.seconds } }
                for var sample in clearest where sample.seconds >= 2 {
                    sample.speaker = target
                    sample.confirmed = true
                    owner.add(sample)
                }
                store.saveOwnerVoice(owner)
            } else if let now = store.meeting(id), let name = now.details.speakerNames[target],
                now.details.recognized?.contains(target) != true
            {
                teach(name, best, meeting: id, speaker: target)
            }
        }
    }

    /// Somebody was only assumed to be the user, and the user now says it is
    /// another voice: unless the two sound alike, the first becomes a speaker
    /// of their own instead of being mixed into the user. The same when the
    /// user had picked the first one, and it clearly sounds like somebody else.
    private func giveWay(_ id: String, to speaker: String, isAnswer: Bool) {
        guard let meeting = store.meeting(id) else { return }
        // Lines the user marked themselves are not an assumption.
        let marked = Set(meeting.details.markedMine ?? [])
        let mine = store.segments(of: id).filter { $0.speaker == MeetingSegment.me }
        let words = mine.reduce(0) { $0 + $1.text.wordCount }
        let theirs = mine.filter { marked.contains($0.id) }.reduce(0) { $0 + $1.text.wordCount }
        guard words > 0 else { return }
        guard theirs * 2 < words else {
            // Picked as a whole voice, not line by line: the last answer counts.
            let old = meeting.voiceSamples(MeetingSegment.me), new = meeting.voiceSamples(speaker)
            let picked = store.ownerVoice.samples.contains { $0.meetingID == id && $0.confirmed == true }
            guard isAnswer, picked, let score = VoiceDecider.printScore(new, VoiceProfile(samples: old)), score < tuning.different,
                [old, new].allSatisfy({ $0.reduce(0) { $0 + $1.seconds } >= tuning.enough })
            else { return }
            unmarkMine(id, MeetingSegment.me)
            return moveVoice(id, MeetingSegment.me, to: freshKey(id))
        }
        if !(meeting.details.speakerNames[MeetingSegment.me] ?? "").isEmpty {
            // The user already said who that is.
        } else if meeting.voiceSamples(MeetingSegment.me).isEmpty || meeting.voiceSamples(speaker).isEmpty {
            // Nothing to compare: only a voice Sotto knew stays.
            guard meeting.details.meByVoice != true else { return }
        } else if sameSound(meeting, MeetingSegment.me, speaker) {
            return
        }
        moveVoice(id, MeetingSegment.me, to: freshKey(id), keeping: marked)
    }

    /// Gives a voice another key, with what it sounds like. The lines in
    /// `keeping` stay where they are.
    func moveVoice(_ id: String, _ speaker: String, to key: String, keeping: Set<String> = []) {
        var changes: [String: (speaker: String, echo: Bool)] = [:]
        for segment in store.segments(of: id) where segment.speaker == speaker && !keeping.contains(segment.id) { changes[segment.id] = (key, segment.echo) }
        store.relabelSegments(id, changes)
        store.updateMeeting(id) {
            let sound = $0.details.heard?[speaker].map { heard in
                HeardVoice(samples: heard.samples.map { sample in
                    var sample = sample
                    sample.speaker = key
                    return sample
                })
            }
            $0.details.heard?[speaker] = nil
            $0.details.heard?[key] = sound
            $0.details.lostVoices = $0.details.lostVoices?.map { $0 == speaker ? key : $0 }
            // Its name and its answers go along.
            $0.details.speakerNames[key] = $0.details.speakerNames.removeValue(forKey: speaker)
            if $0.details.recognized?.contains(speaker) == true {
                $0.details.recognized = $0.details.recognized?.map { $0 == speaker ? key : $0 }
            }
            let guess = $0.details.suggestions?.removeValue(forKey: speaker)
            if let guess { $0.details.suggestions?[key] = guess }
            let no = $0.details.rejected?.removeValue(forKey: speaker)
            if let no { $0.details.rejected?[key] = no }
            $0.details.done = Self.moved($0.details.done, [speaker: key])
            if speaker == MeetingSegment.me { $0.details.meByVoice = nil }
        }
        // And so does what it taught.
        store.saveTerms(store.terms.compactMap { person in
            func moved(_ sample: VoiceSample) -> String? {
                guard sample.meetingID == id, let from = sample.speaker, from == speaker || from.hasPrefix(speaker + "/") else { return nil }
                return key + from.dropFirst(speaker.count)
            }
            guard person.profile?.samples.contains(where: { moved($0) != nil }) == true else { return nil }
            var person = person
            person.updateVoice { profile in
                for index in profile.samples.indices { profile.samples[index].speaker = moved(profile.samples[index]) ?? profile.samples[index].speaker }
            }
            return person
        })
    }

    /// The voice taken for the user is somebody else.
    func notMe(_ id: String, now key: String) { correcting(id, "Not your voice") { moveVoice(id, MeetingSegment.me, to: key) } }

    /// "This is me" for the voice that already counts as the user, so that it can be undone.
    func confirmOwnVoice(_ id: String) { correcting(id, "Your voice") { confirmMe(id) } }

    /// The user confirmed the voice that already counts as theirs.
    private func confirmMe(_ id: String) {
        guard let meeting = store.meeting(id) else { return }
        // Whoever it was taken for has not been heard here after all.
        unlearn(meeting: id, speaker: MeetingSegment.me)
        let lines = store.segments(of: id).filter { $0.speaker == MeetingSegment.me }.map(\.id)
        store.updateMeeting(id) {
            let old = $0.details.speakerNames.removeValue(forKey: MeetingSegment.me)
            $0.details.recognized?.removeAll { $0 == MeetingSegment.me }
            if let old { unexpect(old, in: &$0) }
            let sure = Set(lines).subtracting($0.details.unsure ?? [])
            $0.details.markedMine = sure.isEmpty ? nil : sure.sorted()
            $0.details.askMe = nil
            $0.details.noneIsMe = nil
        }
        var owner = store.ownerVoice
        for var sample in meeting.voiceSamples(MeetingSegment.me) where sample.seconds >= 2 {
            owner.samples.removeAll { $0.meetingID == id && $0.source == sample.source }
            sample.confirmed = true
            owner.add(sample)
        }
        if owner != store.ownerVoice { store.saveOwnerVoice(owner) }
    }

    /// The voices at the microphone the user can pick theirs from, or
    /// nothing once they answered.
    func voicesToChoose(_ meeting: Meeting) -> [String] {
        let there = Set(meeting.marked(store.segments(of: meeting.id)).spoken.map(\.speaker))
        let open = (meeting.details.askMe ?? []).filter { key in
            guard there.contains(key) else { return false }
            if case .given = meeting.nameSource(for: key) { return false }
            return true
        }
        return there.contains(MeetingSegment.me) ? [] : open
    }

    /// "None of these is me." Not asked again in this meeting.
    func noneIsMe(_ id: String) {
        correcting(id, "None of these is you") {
            store.updateMeeting(id) {
                $0.details.askMe = nil
                $0.details.noneIsMe = true
            }
        }
    }

    /// Ticked items follow their voice to its new key. Without one, the name they were ticked under decides.
    private static func moved(_ done: [DoneTask]?, _ keys: [String: String], onlyKnown: Bool = false) -> [DoneTask]? {
        done?.map { tick in
            guard let speaker = tick.speaker else { return tick }
            var tick = tick
            tick.speaker = keys[speaker] ?? (onlyKnown ? nil : speaker)
            return tick
        }
    }

    // MARK: Earlier meetings

    /// Looks for the same voice, still without a name, in earlier meetings.
    /// Only their stored prints are compared: the audio is usually gone, and
    /// who said which line there does not change.
    /// Where the name it replaces was put by Sotto, the new one is offered too.
    private func offerEarlier(_ name: String, replacing old: String?, from id: String, samples: [VoiceSample]) {
        earlierOffer = nil
        guard !samples.isEmpty else { return }
        // Confirming a name corrects nothing.
        let old = old == name ? nil : old
        let person = VoiceDecider.Person(id: name, name: name, profile: VoiceProfile(samples: samples))
        var decider = VoiceDecider()
        decider.people = [person]
        // Whoever has that name may really talk in those meetings.
        if let old, let theirs = knownPerson(old), theirs.knowsVoice, !samePerson(old, name) {
            decider.people.append(.init(id: theirs.id, name: old, profile: theirs.voiceProfile))
        }
        decider.owner = store.ownerVoice.profile
        var places: [EarlierOffer.Place] = []
        for meeting in store.meetings where meeting.id != id && meeting.status == .done && !meeting.unreadable {
            var open: [String: [VoiceSample]] = [:]
            for key in meeting.voiceKeys where key != MeetingSegment.me {
                switch meeting.nameSource(for: key) {
                case .unknown, .suggested: open[key] = meeting.voiceSamples(key)
                case .recognized where old != nil && meeting.details.speakerNames[key] == old: open[key] = meeting.voiceSamples(key)
                default: break
                }
            }
            guard !open.isEmpty, let key = decider.match(open).sure.first(where: { $0.value.id == person.id })?.key,
                meeting.details.rejected?[key]?.contains(VocabularyText.key(name)) != true
            else { continue }
            places.append(.init(meetingID: meeting.id, speaker: key))
        }
        if !places.isEmpty { earlierOffer = EarlierOffer(meetingID: id, name: name, places: places, replacing: old) }
    }

    /// Names the voice in the earlier meetings that were offered. It is shown
    /// as recognized there, and teaches nothing: nobody checked it. Their
    /// notes and Markdown copies are left as they are; Write Again is there for that.
    func acceptEarlier() {
        guard let offer = earlierOffer else { return }
        earlierOffer = nil
        for place in offer.places {
            // Named in the meantime: that answer stands.
            guard let there = store.meeting(place.meetingID) else { continue }
            switch there.nameSource(for: place.speaker) {
            case .unknown, .suggested: break
            case .recognized where offer.replacing != nil && there.details.speakerNames[place.speaker] == offer.replacing: break
            default: continue
            }
            correcting(place.meetingID, "Named \(offer.name)", refresh: false) {
                store.updateMeeting(place.meetingID) {
                    let old = $0.details.speakerNames[place.speaker]
                    $0.details.speakerNames[place.speaker] = offer.name
                    $0.details.recognized = Array(Set(($0.details.recognized ?? []) + [place.speaker])).sorted()
                    $0.details.suggestions?[place.speaker] = nil
                    if let old { unexpect(old, in: &$0) }
                    expect(offer.name, in: &$0)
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
        guard let meeting = store.meeting(id), canSeparateAgain(meeting), !separating.contains(id) else { return }
        recognizeExport(id)
        separating.insert(id)
        setWorking(id, "Telling voices apart")
        let done = await separateKept(id)
        separating.remove(id)
        setWorking(id, nil)
        guard done else { return }
        renameInNotes(id)
        exportMarkdown(id)
        backups.scheduleSoon()
    }

    /// Gives lines that were added to a finished meeting to its voices. Who
    /// said the lines in `known`, and every name, stays as it is.
    func placeLines(_ id: String, besides known: Set<String>) async {
        let forgets = store.forgets
        // Until somebody listened, whose they are is only assumed: from the
        // microphone, where more than one person talks.
        let others = Set(store.segments(of: id).filter { known.contains($0.id) }.map { "\($0.track.rawValue)/\($0.speaker)" })
        let assumed = store.segments(of: id).filter { line in
            !known.contains(line.id) && others.contains { $0.hasPrefix("\(line.track.rawValue)/") && $0 != "\(line.track.rawValue)/\(line.speaker)" }
        }.map(\.id)
        setUnsure(id) { $0.union(assumed) }
        guard let outcome = await decideVoices(id) else { return }
        let segments = store.segments(of: id)
        // Whose voice each one is, by the words that voice already has.
        var votes: [String: [String: Int]] = [:]
        for segment in segments.spoken where known.contains(segment.id) {
            for piece in outcome.splits[segment.id]?.map(\.segment) ?? [segment] {
                guard let voice = outcome.labels[piece.id]?.speaker else { continue }
                votes[voice, default: [:]][segment.speaker, default: 0] += piece.text.wordCount
            }
        }
        let new = Set(segments.map(\.id)).subtracting(known)
        guard store.splitSegments(id, outcome.splits.filter { new.contains($0.key) }) else { return }
        // One recording may not have been heard at all: its lines stay a guess.
        let added = Set(store.segments(of: id).map(\.id)).subtracting(known).intersection(outcome.labels.keys)
        setUnsure(id) { $0.subtracting(added).union(outcome.unsure.intersection(added)) }
        var keys = votes.compactMapValues { $0.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
        for segment in store.segments(of: id) where !known.contains(segment.id) {
            guard let label = outcome.labels[segment.id] else { continue }
            if keys[label.speaker] == nil {
                // Somebody who was not heard before.
                let key = label.speaker == MeetingSegment.me ? label.speaker : freshKey(id)
                keys[label.speaker] = key
                store.updateMeeting(id) {
                    // A voice that was forgotten, now or before, does not come back this way.
                    guard store.forgets == forgets, $0.details.lostVoices?.contains(key) != true,
                        let heard = outcome.heard[label.speaker], $0.details.heard?[key] == nil
                    else { return }
                    $0.details.heard = ($0.details.heard ?? [:]).merging([key: heard]) { old, _ in old }
                }
            }
            store.relabelSegments(id, [segment.id: (keys[label.speaker]!, label.echo)])
        }
    }

    func setUnsure(_ id: String, _ change: (Set<String>) -> Set<String>) {
        store.updateMeeting(id) {
            let next = change(Set($0.details.unsure ?? []))
            $0.details.unsure = next.isEmpty ? nil : next.sorted()
        }
    }

    /// Stands for "marked as mine" when counting who said the same words before.
    private static let markedVote = "marked"

    private func separateKept(_ id: String) async -> Bool {
        guard let outcome = await decideVoices(id), let now = store.meeting(id) else { return false }
        // Who said each piece before, and which ones the user marked as their own.
        let marked = Set(now.details.markedMine ?? [])
        var before: [String: String] = [:]
        var mine = Set<String>()
        // A voice confirmed as theirs may hold somebody else's lines, and those must be able to leave.
        let picked = marked.intersection(now.details.pickedMine ?? [])
        var claimed = Set<String>()
        for segment in store.segments(of: id) {
            for piece in outcome.splits[segment.id]?.map(\.segment.id) ?? [segment.id] {
                before[piece] = segment.speaker
                if marked.contains(segment.id) { mine.insert(piece) }
                if picked.contains(segment.id) { claimed.insert(piece) }
            }
        }
        // Someone whose print is gone was forgotten: that holds for what is heard now.
        let shown = Set(store.segments(of: id).map(\.speaker))
        let lost = shown.filter {
            switch now.nameSource(for: $0) {
            case .given, .recognized: return $0 != MeetingSegment.me && now.lostPrint($0) && knownPerson(now.name(for: $0))?.knowsVoice != true
            default: return false
            }
        }
        let forgotten = Set(lost.map { VocabularyText.key(now.name(for: $0)) })
        let ownerGone = shown.contains(MeetingSegment.me) && now.lostPrint(MeetingSegment.me) && store.ownerVoice.samples.isEmpty
        for key in now.voiceKeys where key != MeetingSegment.me { unlearn(meeting: id, speaker: key) }
        store.updateMeeting(id) {
            $0.details.speakerNames = [:]
            $0.details.recognized = nil
            $0.details.suggestions = nil
            $0.details.rejected = nil
            $0.details.lostVoices = nil
        }
        apply(outcome, to: id, forgotten: forgotten, owner: ownerGone)
        store.updateMeeting(id) {
            $0.details.markedMine = mine.isEmpty ? nil : mine.sorted()
            $0.details.pickedMine = claimed.isEmpty ? nil : claimed.sorted()
        }

        // What the user said about a voice goes to the voice that now says most of the same words.
        var votes: [String: [String: Int]] = [:]
        for segment in store.segments(of: id).spoken {
            let old = mine.contains(segment.id) ? Self.markedVote : before[segment.id] ?? ""
            votes[segment.speaker, default: [:]][old, default: 0] += segment.text.wordCount
        }
        // A forgotten voice can come out in parts: every one that is mostly theirs goes.
        for (key, olds) in votes where key != MeetingSegment.me {
            if olds.contains(where: { lost.contains($0.key) && $0.value * 2 >= olds.values.reduce(0, +) }) { forgetHere(id, key) }
        }
        // Voices still change keys below, so ticks wait until that is over.
        let ticks = now.details.done
        store.updateMeeting(id) { $0.details.done = nil }
        func given(_ old: String) -> String? {
            now.details.recognized?.contains(old) == true ? nil : now.details.speakerNames[old].flatMap { $0.isEmpty ? nil : $0 }
        }
        // Who each new voice was before: the old one behind most of its words.
        let origins = votes.compactMapValues { olds -> (old: String, words: Int)? in
            guard let best = olds.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), best.value * 10 >= olds.values.reduce(0, +) * 6 else { return nil }
            return (best.key, best.value)
        }
        // One old voice can turn out to be several people. Its name goes to the
        // one that sounds like that person, or else to the one that says most.
        var heirs: [String: (key: String, sounds: Bool, words: Int)] = [:]
        for (key, origin) in origins.sorted(by: { $0.key < $1.key }) {
            let sounds = given(origin.old).map { name in store.meeting(id)?.details.speakerNames[key].map { samePerson($0, name) } ?? false } ?? false
            let held = heirs[origin.old]
            if held == nil || (sounds ? 1 : 0, origin.words) > (held!.sounds ? 1 : 0, held!.words) { heirs[origin.old] = (key, sounds, origin.words) }
        }
        for (key, origin) in origins.sorted(by: { $0.key < $1.key }) {
            let old = origin.old
            if old == Self.markedVote {
                if key != MeetingSegment.me { mergeVoices(id, key, into: MeetingSegment.me, isAnswer: false) }
                if ownerGone { forgetHere(id, MeetingSegment.me) }
                continue
            }
            var given = given(old)
            // Two people who were one voice before cannot both be who the user named.
            if let heir = heirs[old]?.key, heir != key, let meeting = store.meeting(id), !sameSound(meeting, key, heir) { given = nil }
            store.updateMeeting(id) {
                let guessed = $0.details.recognized?.contains(key) == true ? $0.details.speakerNames[key] : nil
                defer { if let guessed { unexpect(guessed, in: &$0) } }
                if let given {
                    $0.details.speakerNames[key] = given
                    $0.details.recognized?.removeAll { $0 == key }
                    $0.details.suggestions?[key] = nil
                }
                if let no = now.details.rejected?[old] {
                    $0.details.rejected = ($0.details.rejected ?? [:]).merging([key: no]) { $0 + $1 }
                    if let name = $0.details.suggestions?[key]?.name, no.contains(VocabularyText.key(name)) {
                        $0.details.suggestions?[key] = nil
                    }
                    if let name = $0.details.speakerNames[key], $0.details.recognized?.contains(key) == true,
                        no.contains(VocabularyText.key(name))
                    {
                        $0.details.speakerNames[key] = nil
                        $0.details.recognized?.removeAll { $0 == key }
                    }
                }
            }
            if let given, let samples = store.meeting(id)?.voiceSamples(key) {
                clearTwins(id, of: key, called: given)
                teach(given, samples, meeting: id, speaker: key)
            }
        }
        // Single lines the user said are theirs stay theirs, whatever voice they went to.
        if !claimed.isEmpty {
            // Somebody else has the user's place: they keep their lines, under a key of their own.
            if !(store.meeting(id)?.details.speakerNames[MeetingSegment.me] ?? "").isEmpty { moveVoice(id, MeetingSegment.me, to: freshKey(id)) }
            let strays = store.segments(of: id).filter { claimed.contains($0.id) && $0.speaker != MeetingSegment.me }
            store.relabelSegments(id, Dictionary(strays.map { ($0.id, (MeetingSegment.me, $0.echo)) }, uniquingKeysWith: { first, _ in first }))
            setUnsure(id) { $0.subtracting(claimed) }
        }
        // Of the other marked lines, those that went to somebody else or are in doubt are no longer the user's word.
        let still = Set(store.segments(of: id).filter { $0.speaker == MeetingSegment.me }.map(\.id))
        store.updateMeeting(id) {
            let left = mine.intersection(still).subtracting($0.details.unsure ?? [])
            $0.details.markedMine = left.isEmpty ? nil : left.sorted()
        }
        askAboutLostNames(id, votes.mapValues { olds in
            Dictionary(olds.compactMap { old, words in given(old).map { ($0, words) } }, uniquingKeysWith: +)
        })
        store.updateMeeting(id) { for name in Set(now.details.speakerNames.values) { unexpect(name, in: &$0) } }
        // Each old voice is now the one that says most of its words.
        var went: [String: [String: Int]] = [:]
        for segment in store.segments(of: id).spoken {
            if let old = before[segment.id] { went[old, default: [:]][segment.speaker, default: 0] += segment.text.wordCount }
        }
        let newKeys = went.compactMapValues { keys -> String? in
            guard let best = keys.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), best.value * 10 >= keys.values.reduce(0, +) * 6 else { return nil }
            return best.key
        }
        store.updateMeeting(id) { $0.details.done = Self.moved(ticks, newKeys, onlyKnown: true) }
        corrections[id] = nil
        return true
    }

    /// A name the user gave that fits no voice well enough becomes a question
    /// about the voice with the most of its words, instead of being lost.
    private func askAboutLostNames(_ id: String, _ words: [String: [String: Int]]) {
        let speakers = Set(store.segments(of: id).spoken.map(\.speaker))
        let names = Set(words.values.flatMap(\.keys))
        store.updateMeeting(id) { meeting in
            for name in names.sorted() where !meeting.details.speakerNames.values.contains(where: { samePerson($0, name) }) {
                let voices = words.filter { key, _ in
                    guard key != MeetingSegment.me, speakers.contains(key) else { return false }
                    if case .unknown = meeting.nameSource(for: key) { return true }
                    // What the user said counts for more than what Sotto works out.
                    guard case .suggested(let guess) = meeting.nameSource(for: key) else { return false }
                    return guess.reason != .before || (words[key]?[guess.name] ?? 0) < (words[key]?[name] ?? 0)
                }
                guard let best = voices.max(by: { ($0.value[name] ?? 0, $1.key) < ($1.value[name] ?? 0, $0.key) }), best.value[name] ?? 0 > 0
                else { continue }
                meeting.details.suggestions = (meeting.details.suggestions ?? [:]).merging([best.key: NameSuggestion(name: name, reason: .before)]) { $1 }
            }
        }
    }

    /// Takes one voice of a meeting out of what is known, here and in every profile.
    func forgetHere(_ id: String, _ speaker: String) {
        unlearn(meeting: id, speaker: speaker)
        store.dropPrints(id) { $0 == speaker }
        store.updateMeeting(id) { $0.details.lostVoices = Set($0.details.lostVoices ?? []).union([speaker]).sorted() }
        // An older state still holds the print.
        corrections[id] = nil
    }
}
