import Foundation

/// How Sotto told people apart up to 0.2: the microphone is "me", the call
/// is "them", and only the call is split by voice, a whole transcript segment
/// at a time. Kept as it was, for comparing on the same recording (see
/// docs/voice-evaluation.md). Nothing in normal use calls it.
extension MeetingController {
    /// Splits the call audio into voices and remembers what each sounds
    /// like. With one voice the call stays "them"; with more, each gets a key.
    func separateBySource(_ id: String, file: String, expected: Int) async {
        var found = await savedSourceVoices?(id, expected >= 2 ? expected : nil)
        if found == nil {
            guard let samples = try? AudioJournal.read(url: Paths.meetingAudioFile(file), vault: vault),
                samples.count > AudioJournal.sampleRate * 2
            else { return }
            found = try? await sourceSeparator.voices(in: samples, maxSpeakers: expected >= 2 ? expected : nil)
        }
        guard var voices = found else { return }
        // A stray second of noise is not a person.
        let total = voices.seconds.values.reduce(0, +)
        let real = Set(voices.seconds.filter { $0.value >= max(3, total * 0.03) }.keys)
        voices.spans.removeAll { !real.contains($0.speaker) }
        voices.prints = voices.prints.filter { real.contains($0.key) }

        let segments = store.segments(of: id)
        let assigned = SourceSeparator.assign(segments, from: voices.spans)
        let heard = Set(assigned.values)
        guard heard.count > 1 else {
            // One voice on the call is simply "them"; its print is still worth keeping.
            let only = heard.first ?? voices.prints.keys.first
            if let only, let print = voices.prints[only] {
                store.updateMeeting(id) { $0.details.voices = [MeetingSegment.them: print] }
            }
            return
        }
        var changes: [String: (speaker: String, echo: Bool)] = [:]
        for segment in segments {
            if let speaker = assigned[segment.id] { changes[segment.id] = (speaker, segment.echo) }
        }
        store.relabelSegments(id, changes)
        store.updateMeeting(id) { $0.details.voices = voices.prints.filter { heard.contains($0.key) } }
    }

    /// Names the voices Sotto has heard before, and the one remaining voice
    /// when exactly one expected person is left.
    func recognizeBySource(_ id: String) {
        guard let meeting = store.meeting(id), let voices = meeting.details.voices, !voices.isEmpty else { return }
        let unnamed = voices.filter { (meeting.details.speakerNames[$0.key] ?? "").isEmpty }
        let people = store.terms.filter { $0.kind == .person && $0.voice != nil }
        let matches = VoicePrints.match(unnamed, people: people)
        var names = meeting.details.speakerNames
        var recognized = meeting.details.recognized ?? []
        for (key, person) in matches {
            names[key] = person.text
            recognized.append(key)
        }
        // Someone expected and not yet heard, and one voice nobody claimed: that is them.
        let named = Set(names.values.map(VocabularyText.key))
        let waiting = meeting.details.people.filter { !named.contains(VocabularyText.key($0)) }
        let open = voices.keys.filter { (names[$0] ?? "").isEmpty }
        if waiting.count == 1, open.count == 1, let key = open.first {
            names[key] = waiting[0]
            if let print = voices[key] { learnBySource(waiting[0], print) }
        }
        guard names != meeting.details.speakerNames else { return }
        store.updateMeeting(id) {
            $0.details.speakerNames = names
            $0.details.recognized = recognized.isEmpty ? nil : recognized
            for name in names.values where !$0.details.people.contains(where: { VocabularyText.key($0) == VocabularyText.key(name) }) {
                $0.details.people.append(name)
            }
            if $0.details.autoTitle { $0.details.title = Meeting.title(with: $0.details.people, at: $0.createdAt) }
        }
    }

    /// Remembers what a named person sounds like, on their Directory entry.
    /// Someone new is added to the Directory as a person.
    func learnBySource(_ name: String, _ print: [Float]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !print.isEmpty else { return }
        let key = VocabularyText.key(trimmed)
        var person = store.terms.first { $0.key == key }
            ?? VocabularyTerm(
                text: trimmed, source: .meetings, fixCase: !English.isEveryday(trimmed), kind: .person)
        person.voice = VoicePrints.merged(person.voice, count: person.voiceCount ?? 0, with: print)
        person.voiceCount = (person.voiceCount ?? 0) + 1
        store.saveTerms([person])
    }
}
