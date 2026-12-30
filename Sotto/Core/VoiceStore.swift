import Foundation

/// A name Sotto is guessing for a voice. Shown as a question, never applied
/// until the user says yes.
struct NameSuggestion: Codable, Hashable {
    enum Reason: String, Codable {
        /// Sounds like someone, but not surely enough.
        case voice
        /// They said their own name.
        case introduced
        /// They answered when someone said this name.
        case addressed
        /// The only expected person nobody has been matched to.
        case lastOne
        /// The user gave this name to some of the same words before.
        case before
        /// Too few words to judge the voice by: this is who it sounds most like.
        case brief

        init(from decoder: Decoder) throws {
            self = Reason(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .voice
        }
    }

    var name: String
    var reason: Reason
    /// The line it came from, for the two reasons that come from words.
    var quote: String?
}

/// One voice in a meeting, as numbers.
struct HeardVoice: Codable, Hashable {
    /// One per source it was heard on.
    var samples: [VoiceSample] = []
    var seconds: Double { samples.reduce(0) { $0 + $1.seconds } }
}

extension Meeting {
    /// How a voice got the name it shows.
    enum NameSource {
        /// The user gave it.
        case given
        /// Sotto recognized the voice and is sure.
        case recognized
        /// Nobody named it; Sotto has a guess to offer.
        case suggested(NameSuggestion)
        case unknown
    }

    func nameSource(for speaker: String) -> NameSource {
        if speaker.hasSuffix(MeetingSegment.maybe) {
            return .suggested(NameSuggestion(name: name(for: String(speaker.dropLast(MeetingSegment.maybe.count))), reason: .brief))
        }
        if !(details.speakerNames[speaker] ?? "").isEmpty {
            return details.recognized?.contains(speaker) == true ? .recognized : .given
        }
        if speaker == MeetingSegment.me { return details.meByVoice == true ? .recognized : .given }
        if speaker == MeetingSegment.them, onlyTypedPerson != nil { return .given }
        if let suggestion = details.suggestions?[speaker] { return .suggested(suggestion) }
        return .unknown
    }

    /// The hearings of one voice, including a print saved before profiles existed.
    func voiceSamples(_ speaker: String) -> [VoiceSample] {
        if let heard = details.heard?[speaker] { return heard.samples }
        guard let old = details.voices?[speaker], !old.isEmpty else { return [] }
        return [
            VoiceSample(
                print: old, seconds: 15, source: .call, heardAt: createdAt, meetingID: id, speaker: speaker)
        ]
    }

    /// True when the print of this voice was forgotten. One that never had a print is not.
    func lostPrint(_ speaker: String) -> Bool {
        details.lostVoices?.contains(speaker) == true && voiceSamples(speaker).isEmpty
    }

    /// Every voice there are numbers for.
    var voiceKeys: Set<String> {
        Set(details.heard?.keys.map { $0 } ?? []).union(details.voices?.keys.map { $0 } ?? [])
    }
}

extension Meeting.Details {
    /// Up to 0.2 the last voice without a name got the last expected name, and
    /// nothing said that it was a guess. It only did so when every other
    /// voice had been recognized. `heard` is set once a newer version
    /// corrected anything, so a name confirmed since stays confirmed.
    mutating func markLeftover() {
        guard heard == nil, let voices, let sure = recognized, !sure.isEmpty else { return }
        let rest = voices.keys.filter { !sure.contains($0) }
        // It took one voice left and one name left, so nobody can still be waiting,
        // and every voice with a name was one it had heard.
        let names = Set(speakerNames.values.map(VocabularyText.key))
        guard rest.count == 1, let name = speakerNames[rest[0]], !name.isEmpty, voices.count == speakerNames.count,
            people.contains(where: { VocabularyText.key($0) == VocabularyText.key(name) }),
            people.allSatisfy({ names.contains(VocabularyText.key($0)) })
        else { return }
        recognized = sure + rest
    }
}

// MARK: Storage

extension Store {
    /// Word times and the owner's voice sit in tables of their own, so
    /// history saved by earlier versions opens unchanged.
    static let voiceSchema = """
        CREATE TABLE IF NOT EXISTS segment_words (
            segment_id TEXT PRIMARY KEY,
            meeting_id TEXT NOT NULL,
            words_enc BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_segment_words_meeting ON segment_words(meeting_id);
        CREATE TABLE IF NOT EXISTS owner_voice (
            id TEXT PRIMARY KEY,
            data_enc BLOB NOT NULL
        );
        """

    private func persistWords(_ words: [WordTime], segment: String, meeting: String) throws {
        guard !words.isEmpty else { return }
        let sealed = try vault.seal(try JSONEncoder().encode(words), context: segment + ":words")
        try db.run(
            "INSERT OR REPLACE INTO segment_words (segment_id, meeting_id, words_enc) VALUES (?,?,?)",
            [.text(segment), .text(meeting), .blob(sealed)])
    }

    /// Keeps when each word of a segment was said, as seconds from the start of the segment.
    func saveWords(_ words: [WordTime], for segment: MeetingSegment) {
        do {
            try persistWords(words, segment: segment.id, meeting: segment.meetingID)
        } catch {
            NSLog("Sotto: could not save word times (%@)", String(describing: type(of: error)))
        }
    }

    /// Word times by segment id. Read when voices are told apart, not kept in memory.
    func words(of meetingID: String) -> [String: [WordTime]] {
        let vault = self.vault
        let rows = try? db.query(
            "SELECT segment_id, words_enc FROM segment_words WHERE meeting_id = ?", [.text(meetingID)]
        ) { row -> (String, [WordTime])? in
            guard let id = row.text(0), let blob = row.blob(1),
                let data = try? vault.open(blob, context: id + ":words"),
                let words = try? JSONDecoder().decode([WordTime].self, from: data)
            else { return nil }
            return (id, words)
        }
        return Dictionary((rows ?? []).compactMap { $0 }, uniquingKeysWith: { first, _ in first })
    }

    /// Word times are only for telling voices apart, which needs the recording.
    func dropWords(of meetingID: String) {
        try? db.run("DELETE FROM segment_words WHERE meeting_id = ?", [.text(meetingID)])
    }

    func words(ofSegment id: String) -> [WordTime]? {
        let rows = try? db.query("SELECT words_enc FROM segment_words WHERE segment_id = ?", [.text(id)]) { $0.blob(0) }
        guard let blob = rows?.first ?? nil, let data = try? vault.open(blob, context: id + ":words") else { return nil }
        return try? JSONDecoder().decode([WordTime].self, from: data)
    }

    struct SegmentPiece {
        var segment: MeetingSegment
        var words: [WordTime]
    }

    /// Replaces segments with the pieces they were cut into, in one
    /// transaction. Refuses pieces that do not carry exactly the same words.
    @discardableResult
    func splitSegments(_ meetingID: String, _ changes: [String: [SegmentPiece]]) -> Bool {
        guard !changes.isEmpty, let before = meetingSegments[meetingID] else { return true }
        let originals = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, pieces) in changes {
            guard let original = originals[id], !pieces.isEmpty,
                pieces.flatMap({ WordTime.split($0.segment.text) }) == WordTime.split(original.text)
            else {
                NSLog("Sotto: a transcript split was refused because it would have changed words")
                return false
            }
        }
        // Before the cut: a piece of a dictation must not show up for a moment either.
        updateMeeting(meetingID) {
            guard let dictated = $0.details.dictated else { return }
            let more = dictated.flatMap { changes[$0]?.map(\.segment.id) ?? [] }.filter { !dictated.contains($0) }
            if !more.isEmpty { $0.details.dictated = dictated + more }
        }
        // A note rests on every piece, and notices when one turns out to be somebody else's.
        if side(meetingID).lines != nil {
            updateSide(meetingID) { side in
                side.lines = side.lines?.map { line in
                    guard line.sources.contains(where: { changes[$0] != nil }) else { return line }
                    var line = line
                    line.sources = line.sources.flatMap { id in changes[id].map { [id] + $0.map(\.segment.id).filter { $0 != id } } ?? [id] }
                    for (id, pieces) in changes {
                        for piece in pieces {
                            if let name = line.said?[id] { line.said?[piece.segment.id] = name }
                            if let voice = line.voices?[id] { line.voices?[piece.segment.id] = voice }
                        }
                    }
                    return line
                }
            }
        }
        do {
            try db.exec("BEGIN IMMEDIATE")
            for (id, pieces) in changes {
                try db.run("DELETE FROM meeting_segment WHERE id = ?", [.text(id)])
                try db.run("DELETE FROM segment_words WHERE segment_id = ?", [.text(id)])
                for piece in pieces {
                    try persist(piece.segment)
                    try persistWords(piece.words, segment: piece.segment.id, meeting: meetingID)
                }
            }
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            NSLog("Sotto: could not split part of a meeting (%@)", String(describing: type(of: error)))
            return false
        }
        meetingSegments[meetingID] = before.flatMap { changes[$0.id]?.map(\.segment) ?? [$0] }
            .enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        return true
    }

    // MARK: The owner's voice

    static func readOwnerVoice(db: SQLiteDB, vault: Vault) -> OwnerVoice {
        let rows = try? db.query("SELECT data_enc FROM owner_voice WHERE id = 'owner'") { $0.blob(0) }
        guard let blob = rows?.first ?? nil, let data = try? vault.open(blob, context: "owner:voice"),
            let voice = try? JSONDecoder().decode(OwnerVoice.self, from: data)
        else { return OwnerVoice() }
        return voice
    }

    func saveOwnerVoice(_ voice: OwnerVoice) {
        do {
            let sealed = try vault.seal(try JSONEncoder().encode(voice), context: "owner:voice")
            try db.run("INSERT OR REPLACE INTO owner_voice (id, data_enc) VALUES ('owner', ?)", [.blob(sealed)])
            ownerVoice = voice
        } catch {
            NSLog("Sotto: could not save a voice (%@)", String(describing: type(of: error)))
        }
    }

    // MARK: Forgetting

    /// Forgets the owner's voice, here and in every meeting.
    func forgetOwnerVoice() {
        try? db.run("DELETE FROM owner_voice")
        ownerVoice = OwnerVoice()
        forgets += 1
        onForget?()
        ownerForgotten = Date()
        noteForgotten([MeetingSegment.me])
        for meeting in meetings { dropOwnerPrints(meeting.id) }
    }

    /// Takes the owner's voice out of one meeting, also where it was only likely theirs.
    func dropOwnerPrints(_ id: String) {
        let likely = meeting(id)?.details.likelyMe
        dropPrints(id) { $0 == MeetingSegment.me || $0 == likely }
        updateMeeting(id) { $0.details.likelyMe = nil }
    }

    /// Forgets what people sound like: their profiles, and the prints of
    /// voices that carry their name in any meeting. Their names stay.
    func forgetVoices(of ids: Set<String>) {
        let people = terms.filter { ids.contains($0.id) }
        if people.contains(where: { $0.kind == .person }) {
            forgets += 1
            onForget?()
        }
        saveTerms(people.filter(\.knowsVoice).map { person in
            var person = person
            person.updateVoice { $0.samples = [] }
            return person
        })
        // A name they had before counts, unless somebody else has it now.
        let others = Set(terms.filter { $0.kind == .person && !ids.contains($0.id) }.map(\.key))
        let keys = Set(people.filter { $0.kind == .person }.flatMap { person in
            [person.key] + person.aliases.map(VocabularyText.key)
                + (person.formerNames ?? []).map(VocabularyText.key).filter { !others.contains($0) }
        })
        guard !keys.isEmpty else { return }
        for key in keys { forgotten[key] = Date() }
        noteForgotten(keys)
        for meeting in meetings { dropPrints(meeting.id, of: keys) }
    }

    /// Takes the voices that carry one of these names out of a meeting, and
    /// the ones Sotto was only guessing it for. A guess made from the sound goes too.
    func dropPrints(_ id: String, of names: Set<String>) {
        guard let meeting = meeting(id), !names.isEmpty else { return }
        dropPrints(id) { key in
            names.contains(VocabularyText.key(meeting.name(for: key)))
                || meeting.details.suggestions?[key].map { names.contains(VocabularyText.key($0.name)) } == true
        }
        updateMeeting(id) {
            guard let guesses = $0.details.suggestions else { return }
            let left = guesses.filter { $0.value.reason != .voice || !names.contains(VocabularyText.key($0.value.name)) }
            $0.details.suggestions = left.isEmpty ? nil : left
        }
    }

    /// A meeting that is not finished yet must not learn them at its end, also after a crash.
    private func noteForgotten(_ names: Set<String>) {
        // Nor one whose recording waits to be tried again: it goes through everything then.
        for meeting in meetings where !meeting.status.isFinished || (meeting.status == .failed && meeting.details.missed != nil) {
            updateMeeting(meeting.id) { $0.details.forgottenNames = Set($0.details.forgottenNames ?? []).union(names).sorted() }
        }
    }

    /// Whose voice was forgotten after this moment.
    func forgotten(since date: Date) -> Set<String> { Set(forgotten.filter { $0.value >= date }.keys) }

    func dropPrints(_ id: String, where matches: (String) -> Bool) {
        updateMeeting(id) { meeting in
            for key in meeting.voiceKeys where matches(key) {
                meeting.details.heard?[key] = nil
                meeting.details.voices?[key] = nil
                meeting.details.lostVoices = Set(meeting.details.lostVoices ?? []).union([key]).sorted()
            }
        }
    }
}
