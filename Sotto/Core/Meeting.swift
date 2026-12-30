import Foundation

/// One recorded call: who was on it, what was said, and the notes written from it.
struct Meeting: Identifiable, Hashable {
    enum Status: String {
        case recording, finishing, done, failed

        var isFinished: Bool { self == .done || self == .failed }
    }

    /// A stretch of one recording, in seconds.
    struct Spot: Codable, Hashable {
        var track: Int
        var start: Double
        var end: Double
    }

    /// A voice the user named while the meeting was running, and where it
    /// talked, so the pass after the call (or after a crash) finds it again.
    struct LiveName: Codable, Hashable {
        var name: String
        var isMe: Bool
        var spots: [Spot]
    }

    /// A Markdown copy: where it is, and what was in it, to tell whether
    /// anybody changed it since.
    struct Export: Codable, Hashable {
        var folder: String
        var name: String
        var digest: Data
        /// Named with the day where the Mac was. Up to 0.2 it was the one in UTC, often the wrong one.
        var isLocalDay: Bool?
    }

    /// The text that is sealed as one blob. Nothing in here reaches disk in the clear.
    struct Details: Codable, Hashable {
        var title = ""
        /// True until the user types a title, so naming the people can still rename it.
        var autoTitle = true
        /// The other people on the call, as typed.
        var people: [String] = []
        /// Names the user gave to speakers, by speaker key.
        var speakerNames: [String: String] = [:]
        var notes: String?
        var notesModel: String?
        /// What each voice on the call sounds like, by speaker key. Numbers
        /// only. Optional so meetings saved before it existed still load.
        var voices: [String: [Float]]?
        /// Speaker keys Sotto named on its own, from a voice heard before.
        var recognized: [String]?
        /// What each voice sounds like, by speaker key, with where it was
        /// heard and which model made the numbers. Replaces `voices`, which
        /// is only read from meetings saved up to 0.2.
        var heard: [String: HeardVoice]?
        /// Names Sotto is guessing, by speaker key.
        var suggestions: [String: NameSuggestion]?
        /// Names the user turned down, by speaker key.
        var rejected: [String: [String]]?
        /// "Me" was decided by the user's voice, not by the microphone.
        var meByVoice: Bool?
        /// The people came from the calendar and nobody checked them: a hint
        /// for who may be there, not enough to name a voice.
        var peopleFromCalendar: Bool?
        /// People Sotto added to the list after naming a voice. Not typed, so
        /// they say nothing about who the other voices are.
        var addedPeople: [String]?
        /// Segments the user said are their own.
        var markedMine: [String]?
        /// Those among them the user picked line by line, not with a whole voice.
        /// They stay theirs whatever voice they turn out to belong to.
        var pickedMine: [String]?
        /// Voices at the microphone the user is asked to pick theirs from.
        /// Empty once they said none of them is.
        var askMe: [String]?
        /// The user said nobody at the microphone is them.
        var noneIsMe: Bool?
        /// The likely one of those. A hint in the question, never applied.
        var likelyMe: String?
        /// Voices named during the call, until the pass after it has used them.
        var liveNames: [LiveName]?
        /// How far the live names had settled each recording, in seconds by
        /// track: what was said later says nothing about whose name it is.
        var liveUntil: [Int: Double]?
        /// Voices whose print was forgotten, by speaker key, so telling them
        /// apart again does not learn them.
        var lostVoices: [String]?
        /// Name keys forgotten before this meeting was finished, "me" for the
        /// owner. Kept here so that a crash does not bring a voice back.
        var forgottenNames: [String]?
        /// Lines of a voice that was too short to judge and went to the one it
        /// sounds most like. Shown as "Someone, maybe Dana" until the user says.
        var unsure: [String]?
        /// Action items the user ticked off.
        var done: [DoneTask]?
        /// What the speech model heard, by line, where a dictionary word won
        /// on the sound and the line says that instead. A line that is cut
        /// later leaves the whole original with its first piece.
        var heardAs: [String: String]?
        /// How the recording was cut into stretches (`SpeechSegmenter.Cutting`).
        /// Nil up to 0.3. Recovery has to cut in the same way.
        var cutting: Int?
        /// Speech that could not be transcribed. The recording is kept for it.
        var missed: [Spot]?
        /// Very quiet speech the model was hardly sure of. It is not written down
        /// and no recording is kept for it, but the page says how much there was.
        var unclear: [Spot]?
        /// Lines at the microphone that were a dictation, not a part of the
        /// meeting. Kept, and left out of everything until the user brings them back.
        var dictated: [String]?
        /// Something changed that the notes do not say yet, for example a name.
        var notesStale: Bool?
        /// The Markdown copy Sotto last wrote.
        var exported: Export?
    }

    let id: String
    var createdAt: Date
    var duration: Double = 0
    var status: Status = .recording
    var details = Details()
    var micFile: String?
    var systemFile: String?
    var sttModel: String?
    var recovered = false
    var error: String?
    /// True when the row exists but could not be decrypted with the current key.
    var unreadable = false

    var title: String { details.title.isEmpty ? Meeting.defaultTitle(createdAt) : details.title }

    static func defaultTitle(_ date: Date) -> String {
        "Meeting, " + date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    static func title(with people: [String], at date: Date) -> String {
        switch people.count {
        case 0: return defaultTitle(date)
        case 1: return "Meeting with \(people[0])"
        case 2: return "Meeting with \(people[0]) and \(people[1])"
        default: return "Meeting with \(people[0]) and \(people.count - 1) others"
        }
    }

    /// Splits "Chris, Dana and Sam" into names.
    static func parsePeople(_ text: String) -> [String] {
        text.replacingOccurrences(of: " and ", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// The people the user typed for this meeting.
    var typedPeople: [String] {
        guard details.peopleFromCalendar != true else { return [] }
        let added = Set((details.addedPeople ?? []).map(VocabularyText.key))
        return details.people.filter { !added.contains(VocabularyText.key($0)) }
    }

    /// With one name typed, a single other voice is that person.
    var onlyTypedPerson: String? { typedPeople.count == 1 ? typedPeople[0] : nil }

    /// The name shown for a speaker key.
    func name(for speaker: String) -> String {
        if speaker.hasSuffix(MeetingSegment.maybe) { return SearchIndex.Person.someone }
        if let custom = details.speakerNames[speaker], !custom.isEmpty { return custom }
        switch speaker {
        case MeetingSegment.me: return "Me"
        case MeetingSegment.them:
            if let only = onlyTypedPerson { return only }
            return typedPeople.count < 2 ? "Them" : "Others"
        default:
            if speaker.hasPrefix("s"), let number = Int(speaker.dropFirst()) { return "Speaker \(number)" }
            return speaker
        }
    }
}

/// One stretch of speech, as the speech model heard it, with the dictionary
/// words that won on the sound (the original is in `Meeting.Details.heardAs`).
struct MeetingSegment: Identifiable, Hashable {
    enum Track: Int {
        /// The user's microphone.
        case mic = 0
        /// What the Mac was playing: everyone else on the call.
        case system = 1
    }

    static let me = "me"
    static let them = "them"
    /// Ends the speaker of a line that is only maybe theirs: "s1?". Never saved, see `Meeting.marked`.
    static let maybe = "?"

    let id: String
    let meetingID: String
    var track: Track
    /// "me", "them", or "s1", "s2"... once voices on the call were told apart.
    var speaker: String
    /// Seconds from the start of the meeting.
    var start: Double
    var end: Double
    var text: String
    /// The microphone picked up the call from the speakers. Kept, but hidden.
    var echo = false
}

extension Array where Element == MeetingSegment {
    /// What is shown and summarized: in time order, without speaker echoes.
    var spoken: [MeetingSegment] {
        filter { !$0.echo }.sorted { ($0.start, $0.track.rawValue) < ($1.start, $1.track.rawValue) }
    }
}

extension Meeting {
    /// Consecutive segments by one speaker, joined into a turn.
    struct Turn: Identifiable, Hashable {
        let id: String
        let speaker: String
        let start: Double
        var text: String
        /// The lines it was joined from, so one of them can be found again.
        var lines: [MeetingSegment] = []
        var segments: [String] { lines.map(\.id) }
    }

    /// The lines with the uncertain ones under a speaker of their own, so that
    /// they never count as something that person said. Everything that shows,
    /// searches or shares a transcript goes through here.
    func marked(_ segments: [MeetingSegment]) -> [MeetingSegment] {
        var segments = segments
        if let dictated = details.dictated, !dictated.isEmpty { segments.removeAll { dictated.contains($0.id) } }
        guard let unsure = details.unsure.map(Set.init), !unsure.isEmpty else { return segments }
        return segments.map { line in
            guard unsure.contains(line.id), !line.speaker.hasSuffix(MeetingSegment.maybe) else { return line }
            var line = line
            line.speaker += MeetingSegment.maybe
            return line
        }
    }

    /// The lines of the transcript that were marked in the captions. Those are
    /// cut elsewhere, so each mark goes to the line it shares most time with.
    static func marked(_ marks: [Spot]?, in segments: [MeetingSegment]) -> Set<String> {
        guard let marks, !marks.isEmpty else { return [] }
        return Set(marks.compactMap { mark in
            segments.filter { $0.track.rawValue == mark.track && $0.start < mark.end + 1.5 && $0.end > mark.start - 1.5 }
                .max { min($0.end, mark.end) - max($0.start, mark.start) < min($1.end, mark.end) - max($1.start, mark.start) }?.id
        })
    }

    static func turns(_ segments: [MeetingSegment]) -> [Turn] {
        var turns: [Turn] = []
        for segment in segments.spoken {
            if let last = turns.last, last.speaker == segment.speaker, segment.start - last.start < 90 {
                turns[turns.count - 1].text += " " + segment.text
                turns[turns.count - 1].lines.append(segment)
            } else {
                turns.append(Turn(id: segment.id, speaker: segment.speaker, start: segment.start, text: segment.text, lines: [segment]))
            }
        }
        return turns
    }

    /// Plain text for the clipboard and for the notes model: "Name: what they said".
    func transcript(_ segments: [MeetingSegment], timestamps: Bool = false) -> String {
        Meeting.turns(marked(segments)).map { turn in
            let stamp = timestamps ? "[\(formatClock(turn.start))] " : ""
            return "\(stamp)\(name(for: turn.speaker)): \(turn.text)"
        }
        .joined(separator: "\n")
    }
}

extension Meeting {
    /// The whole meeting as one Markdown document: what an AI assistant, a
    /// notes app or a colleague needs to pick it up. `me` is what the user is
    /// called ("Me" when empty).
    /// `maybes` are tasks of the notes nobody was heard to take on: they stand apart.
    func markdown(_ segments: [MeetingSegment], me: String = "", maybes: Set<String> = []) -> String {
        let own = me.trimmingCharacters(in: .whitespaces)
        func label(_ speaker: String) -> String {
            speaker == MeetingSegment.me && !own.isEmpty && details.speakerNames[speaker] == nil
                ? own : name(for: speaker)
        }
        let turns = Meeting.turns(marked(segments))
        var people: [String] = []
        for turn in turns where !turn.speaker.hasSuffix(MeetingSegment.maybe) && !people.contains(label(turn.speaker)) { people.append(label(turn.speaker)) }
        for person in details.people where !people.contains(person) { people.append(person) }

        var lines = ["# \(title)", ""]
        lines.append("- Date: \(createdAt.formatted(date: .long, time: .shortened))")
        lines.append("- Length: \(formatClock(duration))")
        if !people.isEmpty { lines.append("- People: \(people.joined(separator: ", "))") }
        lines.append("- Recorded and transcribed on device with Sotto. Names and words can contain recognition mistakes.")
        if let notes = details.notes, !notes.isEmpty {
            lines += ["", "## Notes", ""]
            // The notes' own headings sit one level below.
            let (sure, maybe) = MeetingNotes.apart(notes, maybes)
            lines += sure.components(separatedBy: "\n").map { $0.hasPrefix("## ") ? "#" + $0 : $0 }
            // For an assistant that reads this, too.
            if !maybe.isEmpty { lines += ["", "### Maybe", "Not confirmed: nobody was clearly heard to take these on.", ""] + maybe }
        }
        lines += ["", "## Transcript", ""]
        lines += turns.map { "**\(label($0.speaker))** [\(formatClock($0.start))]: \($0.text)" }
        return lines.joined(separator: "\n") + "\n"
    }

    /// "2026-12-11 Weekly sync.md": sorts by date and is safe as a file name.
    var markdownFileName: String { markdownFileNames[0] }

    /// What Sotto up to 0.2 called it: with the day in Greenwich, so an
    /// evening in America got the next one. Only to find such a file again.
    var oldMarkdownFileName: String { markdownStem(day: .gmt) + ".md" }

    /// The same, and what to use when another file already has that name.
    var markdownFileNames: [String] {
        let time = createdAt.formatted(Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let stem = markdownStem(day: .current)
        return ["", " \(time)"].map { stem + $0 + ".md" } + (2...50).map { "\(stem) \(time) \($0).md" }
    }

    /// Whether a file name still says the title. Its day and time stay as they
    /// were written: somewhere else on earth they would be different ones.
    func isNamed(_ file: String) -> Bool {
        let rest = file.dropFirst(10)
        // Without a title the name has the time in it, too.
        if details.title.isEmpty { return rest.hasPrefix(" Meeting, ") }
        return rest.range(of: "^ \(NSRegularExpression.escapedPattern(for: markdownTitle))( \\d\\d-\\d\\d( \\d+)?)?\\.md$", options: .regularExpression) != nil
    }

    private func markdownStem(day zone: TimeZone) -> String {
        createdAt.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day()) + " " + markdownTitle
    }

    private var markdownTitle: String {
        let safe = title.map { "/:\\?%*|\"<>".contains($0) ? "-" : $0 }
        let name = String(safe).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Meeting" : String(name.prefix(80))
    }
}

extension Date {
    /// For files other programs read: the time on this Mac, and how far that
    /// is from UTC. "2026-12-22T17:30:00-08:00" keeps the day the user knows.
    var exportStamp: String {
        let format = ISO8601DateFormatter()
        format.timeZone = .current
        return format.string(from: self)
    }
}

/// 75 seconds reads as "1:15", an hour and a bit as "1:02:03".
func formatClock(_ seconds: Double) -> String {
    let total = max(0, Int(seconds))
    let (hours, minutes, secs) = (total / 3600, total % 3600 / 60, total % 60)
    if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
    return String(format: "%d:%02d", minutes, secs)
}

// MARK: Storage

extension Store {
    static let meetingSchema = """
        CREATE TABLE IF NOT EXISTS meeting (
            id TEXT PRIMARY KEY,
            created_at REAL NOT NULL,
            duration REAL NOT NULL DEFAULT 0,
            status TEXT NOT NULL,
            details_enc BLOB,
            mic_file TEXT,
            system_file TEXT,
            stt_model TEXT,
            recovered INTEGER NOT NULL DEFAULT 0,
            error TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_meeting_created ON meeting(created_at DESC);
        CREATE TABLE IF NOT EXISTS meeting_segment (
            id TEXT PRIMARY KEY,
            meeting_id TEXT NOT NULL,
            track INTEGER NOT NULL,
            speaker TEXT NOT NULL,
            start REAL NOT NULL,
            end REAL NOT NULL,
            echo INTEGER NOT NULL DEFAULT 0,
            text_enc BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_segment_meeting ON meeting_segment(meeting_id, start);
        """

    func reloadMeetings() throws {
        let vault = self.vault
        meetings = try db.query(
            """
            SELECT id, created_at, duration, status, details_enc, mic_file, system_file, stt_model, recovered, error
            FROM meeting ORDER BY created_at DESC
            """
        ) { row in
            let id = row.text(0) ?? ""
            var meeting = Meeting(id: id, createdAt: Date(timeIntervalSince1970: row.real(1)))
            meeting.duration = row.real(2)
            meeting.status = Meeting.Status(rawValue: row.text(3) ?? "") ?? .failed
            if let blob = row.blob(4) {
                if let data = try? vault.open(blob, context: id + ":meeting"),
                    let details = try? JSONDecoder().decode(Meeting.Details.self, from: data)
                {
                    meeting.details = details
                    meeting.details.markLeftover()
                } else {
                    meeting.unreadable = true
                }
            }
            meeting.micFile = row.text(5)
            meeting.systemFile = row.text(6)
            meeting.sttModel = row.text(7)
            meeting.recovered = row.int(8) != 0
            meeting.error = row.text(9)
            return meeting
        }
        var grouped: [String: [MeetingSegment]] = [:]
        let rows = try db.query(
            "SELECT id, meeting_id, track, speaker, start, end, echo, text_enc FROM meeting_segment ORDER BY start"
        ) { row -> MeetingSegment? in
            guard let id = row.text(0), let meetingID = row.text(1), let blob = row.blob(7),
                let text = try? vault.openString(blob, context: id + ":segment")
            else { return nil }
            return MeetingSegment(
                id: id, meetingID: meetingID, track: MeetingSegment.Track(rawValue: Int(row.int(2))) ?? .system,
                speaker: row.text(3) ?? MeetingSegment.them, start: row.real(4), end: row.real(5), text: text,
                echo: row.int(6) != 0)
        }
        for segment in rows.compactMap({ $0 }) {
            grouped[segment.meetingID, default: []].append(segment)
        }
        meetingSegments = grouped
    }

    func meeting(_ id: String) -> Meeting? {
        meetings.first { $0.id == id }
    }

    func segments(of id: String) -> [MeetingSegment] {
        meetingSegments[id] ?? []
    }

    /// Meetings with every word of the query in the title, people, notes or
    /// anything said, best first. Everything when the query is empty.
    func searchMeetings(_ query: String) -> [Meeting] {
        guard !SearchQuery(query).isEmpty else { return meetings }
        var seen = Set<String>()
        return index.searchNow(query, limit: .max).hits
            .filter { $0.source == .meeting && seen.insert($0.itemID).inserted }
            .compactMap { meeting($0.itemID) }
    }

    /// Called before any audio is captured, so a row always exists.
    @discardableResult
    func beginMeeting(id: String, micFile: String, systemFile: String) throws -> Meeting {
        var meeting = Meeting(id: id, createdAt: Date())
        meeting.micFile = micFile
        meeting.systemFile = systemFile
        try persist(meeting)
        meetings.insert(meeting, at: 0)
        return meeting
    }

    /// Applies a change and commits it to disk before returning.
    func updateMeeting(_ id: String, _ mutate: (inout Meeting) -> Void) {
        guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        var meeting = meetings[index]
        guard !meeting.unreadable else { return }
        mutate(&meeting)
        guard meeting != meetings[index] else { return }
        do {
            try db.exec("BEGIN IMMEDIATE")
            try persist(meeting)
            let side = try keepBeside(meeting)
            try db.exec("COMMIT")
            meetings[index] = meeting
            if let side { meetingSides[id] = side }
        } catch {
            try? db.exec("ROLLBACK")
            NSLog("Sotto: could not save a meeting update (%@)", String(describing: type(of: error)))
        }
    }

    private func persist(_ meeting: Meeting) throws {
        let details = try vault.seal(try JSONEncoder().encode(meeting.details), context: meeting.id + ":meeting")
        try db.run(
            """
            INSERT OR REPLACE INTO meeting
            (id, created_at, duration, status, details_enc, mic_file, system_file, stt_model, recovered, error)
            VALUES (?,?,?,?,?,?,?,?,?,?)
            """,
            [
                .text(meeting.id), .real(meeting.createdAt.timeIntervalSince1970), .real(meeting.duration),
                .text(meeting.status.rawValue), .blob(details), .optional(meeting.micFile),
                .optional(meeting.systemFile), .optional(meeting.sttModel), .bool(meeting.recovered),
                .optional(meeting.error),
            ])
    }

    /// Ticks an action item off, or takes the tick back.
    func setDone(_ isDone: Bool, _ task: PersonPage.Task, at date: Date = Date()) {
        updateMeeting(task.meetingID) {
            var done = $0.details.done ?? []
            done.removeAll { $0 == task.done || ($0.text == task.text && $0.who == task.who && task.origin == .notes) }
            if isDone {
                // Whose it is, as a voice: names can still be corrected.
                done.append(DoneTask(text: task.text, who: task.who, at: date, line: task.origin == .words ? task.hit?.line : nil, speaker: task.speaker))
            }
            $0.details.done = done.isEmpty ? nil : done
        }
        onTick(task.meetingID)
    }

    /// Commits one piece of the transcript. Returns false when it could not be saved.
    @discardableResult
    func addSegment(_ segment: MeetingSegment) -> Bool {
        do {
            try persist(segment)
        } catch {
            NSLog("Sotto: could not save part of a meeting (%@)", String(describing: type(of: error)))
            return false
        }
        var list = meetingSegments[segment.meetingID] ?? []
        let index = list.firstIndex { $0.start > segment.start } ?? list.count
        list.insert(segment, at: index)
        meetingSegments[segment.meetingID] = list
        return true
    }

    /// Changes who said a segment, or whether it is an echo. The text is never changed.
    func relabelSegments(_ meetingID: String, _ changes: [String: (speaker: String, echo: Bool)]) {
        guard !changes.isEmpty, var list = meetingSegments[meetingID] else { return }
        do {
            try db.exec("BEGIN IMMEDIATE")
            for (id, change) in changes {
                try db.run(
                    "UPDATE meeting_segment SET speaker = ?, echo = ? WHERE id = ?",
                    [.text(change.speaker), .bool(change.echo), .text(id)])
            }
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            return
        }
        for index in list.indices {
            if let change = changes[list[index].id] {
                list[index].speaker = change.speaker
                list[index].echo = change.echo
            }
        }
        meetingSegments[meetingID] = list
    }

    func persist(_ segment: MeetingSegment) throws {
        let sealed = try vault.seal(segment.text, context: segment.id + ":segment")
        try db.run(
            """
            INSERT OR REPLACE INTO meeting_segment (id, meeting_id, track, speaker, start, end, echo, text_enc)
            VALUES (?,?,?,?,?,?,?,?)
            """,
            [
                .text(segment.id), .text(segment.meetingID), .int(Int64(segment.track.rawValue)),
                .text(segment.speaker), .real(segment.start), .real(segment.end), .bool(segment.echo),
                .blob(sealed),
            ])
    }

    func deleteMeeting(_ id: String) {
        guard let meeting = meeting(id) else { return }
        for file in [meeting.micFile, meeting.systemFile].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: Paths.meetingAudioFile(file))
        }
        try? db.run("DELETE FROM meeting_segment WHERE meeting_id = ?", [.text(id)])
        try? db.run("DELETE FROM segment_words WHERE meeting_id = ?", [.text(id)])
        try? db.run("DELETE FROM meeting WHERE id = ?", [.text(id)])
        meetings.removeAll { $0.id == id }
        meetingSegments[id] = nil
        try? db.run("DELETE FROM meeting_side WHERE meeting_id = ?", [.text(id)])
        meetingSides[id] = nil
        if todos.contains(where: { $0.meetingID == id }) { todos.removeAll { $0.meetingID == id } }
    }
}

extension Meeting {
    /// Seconds of speech that was too quiet to transcribe. Both sides at the same time count once.
    var unclearSeconds: Double {
        var (sum, until) = (0.0, 0.0)
        for spot in (details.unclear ?? []).sorted(by: { $0.start < $1.start }) {
            sum += max(0, spot.end - max(spot.start, until))
            until = max(until, spot.end)
        }
        return sum
    }

    /// One line for the page, from ten seconds up.
    var unclearLine: String? {
        let seconds = unclearSeconds
        guard seconds >= 10 else { return nil }
        let minutes = Int((seconds / 60).rounded())
        let amount = seconds < 55 ? "\(Int((seconds / 10).rounded()) * 10) seconds were" : minutes == 1 ? "a minute was" : "\(minutes) minutes were"
        return "About \(amount) too quiet to transcribe."
    }
}
