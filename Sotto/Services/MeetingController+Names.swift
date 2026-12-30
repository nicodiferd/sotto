import Foundation

extension MeetingController {
    /// The people of the meeting that runs and of the one before it, for the
    /// dictations next to them: "tell Ilse I will send the plan". Worked out when
    /// it is asked for, and kept nowhere.
    func peopleNearby(now: Date = Date()) -> [String] {
        guard settings.isOn(.meetingNames) else { return [] }
        return Self.peopleNearby(store.meetings, now: now)
    }

    /// How long after its end a meeting is still talked about, in seconds.
    nonisolated static let nearby = 4.0 * 3_600

    static func peopleNearby(_ meetings: [Meeting], now: Date) -> [String] {
        func end(_ meeting: Meeting) -> Date { meeting.createdAt.addingTimeInterval(meeting.duration) }
        let running = meetings.filter { $0.status == .recording && now.timeIntervalSince($0.createdAt) < 24 * 3_600 }
        let last = meetings.filter { $0.status != .recording && $0.createdAt <= now && now.timeIntervalSince(end($0)) < nearby }.max { end($0) < end($1) }
        let people = (running + [last].compactMap { $0 }).flatMap { meeting -> [String] in
            let forgotten = Set(meeting.details.forgottenNames ?? [])
            // Names somebody gave a voice, and no guesses.
            let named = meeting.details.speakerNames.sorted { $0.key < $1.key }.map(\.value)
            return (meeting.details.people + named).filter { !forgotten.contains(VocabularyText.key($0)) }
        }
        return Array(namesToHear(people: people, usual: [], title: "").prefix(40))
    }

    /// Names this one meeting is likely to be about, for its own ear.
    func namesToHear(_ id: String) -> [String] {
        guard let meeting = store.meeting(id) else { return [] }
        guard settings.isOn(.meetingNames) else { return meeting.details.people }
        return Self.namesToHear(people: meeting.details.people, usual: usualPeople(for: meeting), title: meeting.details.autoTitle ? "" : meeting.details.title)
    }

    /// The likelier reading of a doubtful word stands. A name that belongs to
    /// this meeting needs less: it was expected. Plain words stay as they were
    /// heard, because nobody is asked: "we will do it" with a Will on the call.
    static func settle(_ heard: inout Transcriber.Heard, expected: [String], least: Double = expectedChance) {
        let keys = Set(expected.map(VocabularyText.key))
        heard.put(heard.doubts.filter { !$0.isPlain && ($0.chance >= 0.5 || $0.chance >= least && keys.contains($0.term.key)) })
    }
    nonisolated static let expectedChance = 0.3

    /// Attendees first, with their first names, then unusual words of the
    /// title, then who was there the last times.
    static func namesToHear(people: [String], usual: [String], title: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        func add(_ name: String) {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if VocabularyText.key(name).count >= 3, seen.insert(VocabularyText.key(name)).inserted { result.append(name) }
        }
        func addPerson(_ name: String) {
            add(name)
            // "ilse@example.com" from a calendar is not a name to listen for.
            let parts = name.split(separator: " ").map(String.init)
            if parts.count >= 2, !name.contains("@") { add(parts[0]); add(parts[parts.count - 1]) }
        }
        people.filter { !$0.contains("@") }.forEach(addPerson)
        for token in VocabularyMiner.tokens(in: title) where token.word.count >= 4 && !English.isEveryday(token.word) { add(token.word) }
        usual.filter { !$0.contains("@") }.forEach(addPerson)
        return Array(result.prefix(NameFinder.mostExtra))
    }
}
