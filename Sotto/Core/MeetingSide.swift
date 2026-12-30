import CryptoKit
import Foundation

/// What belongs to a meeting next to its transcript: what the user typed
/// during it, and the lines of the notes with what each rests on. Sealed, in a
/// table of its own, so an older Sotto that saves the meeting leaves it alone
/// and typing does not write the whole meeting again.
struct MeetingSide: Codable, Equatable {
    /// Typed by the user during the meeting. Never rewritten.
    var own: String?
    /// The notes line by line. `Meeting.Details.notes` is made from these.
    var lines: [NoteLine]?
    var kind: MeetingKind?
    var length: NotesLength?
    /// Earlier versions, newest first, so that another kind is a click back.
    var earlier: [NotesVersion]?
    /// What the calendar said about it, without links.
    var agenda: String?
    /// Which repeating meeting it is, as the calendar calls it.
    var series: String?
    /// What it was about, in a few words from the notes: the title while nobody typed one.
    var subject: String?
    /// A digest of the notes as they were last made from `lines`.
    var shownAs: Data?
    /// Stretches of the recording no notes could be written for.
    var unread: [Meeting.Spot]?
    /// Parts of `Meeting.Details` that 0.3 does not know. It writes the meeting
    /// without them, so they are kept here as well and put back when it is read.
    var beside: Beside?
    /// When the user dictated, in seconds from the start, until every line is text.
    var dictations: [ClosedRange<Double>]?
    /// What everybody was called when the notes were written, by speaker key.
    var names: [String: String]?
    /// The model read it all and nothing came of it. It would say the same
    /// again, so only the user or a change starts the next try.
    var triedInVain: Bool?
    /// The everyday model wrote these notes, and the large one writes them again as soon as there is room.
    var isDraft: Bool?
    /// How often the large one began and nothing came of it, not counting calls.
    var draftTries: Int?
    /// What the user marked in the captions, by side and time: a line there is not a line of the transcript.
    var marks: [Meeting.Spot]?

    struct Beside: Codable, Equatable {
        var heardAs: [String: String]?
        var dictated: [String]?
        var cutting: Int?

        init(_ details: Meeting.Details) { (heardAs, dictated, cutting) = (details.heardAs, details.dictated, details.cutting) }

        func put(into details: inout Meeting.Details) { (details.heardAs, details.dictated, details.cutting) = (heardAs, dictated, cutting) }
    }

    var isEmpty: Bool { self == MeetingSide() }

    /// Goes up and down with nothing: compares the parts that show in the notes.
    var shown: [NoteLine] { (lines ?? []).filter(\.isShown) }
    var unsure: [NoteLine] { (lines ?? []).filter { $0.state == .unsure } }
    /// True when at least one line is the user's own work.
    var hasEdits: Bool { (lines ?? []).contains { $0.isUsers } }
}

/// One line of the notes.
struct NoteLine: Codable, Equatable, Identifiable {
    enum State: String, Codable {
        /// Written by the model and backed by its lines.
        case written
        /// Typed during the meeting.
        case own
        /// Changed or added by hand. No rewrite touches it.
        case edited
        /// Taken out by hand. A rewrite does not bring it back.
        case hidden
        /// Close to what was said, and not held by the checks. Shown apart, and
        /// nowhere else until the user keeps it.
        case unsure
    }

    var id: String
    var section: String
    var text: String
    var state: State = .written
    /// The transcript lines it rests on.
    var sources: [String] = []
    /// Where the first of them starts, in seconds.
    var start: Double?
    /// Whom the sources were said by, as shown when this was written.
    var said: [String: String]?
    /// And under which voice, by speaker key: the same name may be another person now.
    var voices: [String: String]?
    /// Less important: folded in the notes, never left out.
    var isMinor: Bool?
    /// What it said before the user changed it.
    var original: String?
    /// What it was before it was taken out.
    var hiddenFrom: State?

    var isUsers: Bool { state != .written && state != .unsure }
    /// Part of the notes, and of everything that is made from them.
    var isShown: Bool { state != .hidden && state != .unsure }
}

struct NotesVersion: Codable, Equatable {
    var kind: MeetingKind
    var length: NotesLength
    var lines: [NoteLine]
    var model: String?
    var writtenAt: Date
}

extension MeetingSide {
    static func digest(_ notes: String) -> Data { Data(SHA256.hash(data: Data(notes.utf8))) }

    /// The text every other part of Sotto reads. Headings and "Name: task" are
    /// what the person page and the answers look for.
    static func text(_ lines: [NoteLine], length: NotesLength = .usual) -> String? {
        var out: [String] = []
        var section: String?
        for line in lines where line.isShown && (length == .more || line.section != MeetingKind.points || line.isUsers) {
            if line.section != section {
                section = line.section
                out.append((out.isEmpty ? "" : "\n") + "## \(line.section)")
            }
            // A dash at the start of a typed line would be read as a list in a list.
            let text = line.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            out.append(line.section == MeetingKind.summary ? text : "- \(text)")
        }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }

    /// Notes from before lines were kept, for the first edit.
    static func lines(from notes: String) -> [NoteLine] {
        var section = MeetingKind.summary
        return MeetingNotes.lines(notes).compactMap { line in
            switch line {
            case .heading(let title):
                section = title
                return nil
            case .bullet(let text), .text(let text):
                return NoteLine(id: UUID().uuidString, section: section, text: text)
            }
        }
    }

    /// A new version of the notes with everything the user did to the old one
    /// still in it: what they typed or changed stays where it was, and what
    /// they took out does not come back in other words.
    static func merged(_ fresh: [NoteLine], keeping old: [NoteLine], places: [String: [String]] = [:]) -> [NoteLine] {
        // What was typed is never the writer's to leave out.
        let typed = old.filter { line in line.state == .own && !fresh.contains { $0.state == .own && $0.text == line.text } }
        let fresh = typed + fresh
        let mine = old.filter { $0.state == .edited || $0.state == .hidden }
        guard !mine.isEmpty else { return fresh }
        /// The same task with another verb, from the very same place in the talk.
        func isReworded(_ one: NoteLine, _ two: NoteLine) -> Bool {
            func place(_ line: NoteLine) -> Set<String> { Set(line.sources.isEmpty ? places[line.id] ?? [] : line.sources) }
            guard one.section == MeetingKind.tasks, two.section == MeetingKind.tasks, !place(one).isDisjoint(with: place(two)) else { return false }
            return [two.original, two.text].compactMap { $0 }.contains { text in
                who(one) == who(text, two.section) && TodoText.isOtherVerb(what(one.text), what(text))
            }
        }
        func what(_ text: String) -> String { text.firstIndex(of: ":").map { String(text[text.index(after: $0)...]) } ?? text }
        func isSame(_ one: NoteLine, _ two: NoteLine) -> Bool {
            guard one.section == two.section || Set(one.sources).intersection(two.sources).count > 0 else { return false }
            return [two.original, two.text].compactMap { $0 }.contains { NotesWriter.overlap(one.text, $0) >= 0.75 && who(one) == who($0, two.section) }
        }
        func who(_ line: NoteLine) -> String? { who(line.text, line.section) }
        func who(_ text: String, _ section: String) -> String? {
            guard section == MeetingKind.tasks, let colon = text.firstIndex(of: ":") else { return nil }
            return SearchText.nameKey(String(text[..<colon]))
        }
        // Two that fit may both be something else: then both stay. One that came back word for word is not looked for.
        let reworded = Set(mine.compactMap { old -> String? in
            guard !fresh.contains(where: { $0.state != .own && isSame($0, old) }) else { return nil }
            let fits = fresh.filter { $0.state != .own && isReworded($0, old) }
            return fits.count == 1 ? fits[0].id : nil
        })
        var result = fresh.filter { line in
            if reworded.contains(line.id) { return false }
            // A typed line only goes when it is that very one that was changed.
            return line.state == .own ? !mine.contains { ($0.original ?? $0.text) == line.text && $0.section == line.section } : !mine.contains { isSame(line, $0) }
        }
        for line in mine {
            // After the line that stood before it, or at the end of its section.
            let before = old[..<(old.firstIndex { $0.id == line.id } ?? 0)].last { $0.section == line.section }
            if let before, let at = result.firstIndex(where: { $0.id == before.id || $0.text == before.text }) {
                result.insert(line, at: at + 1)
            } else if let at = result.lastIndex(where: { $0.section == line.section }) {
                result.insert(line, at: before == nil ? result.firstIndex { $0.section == line.section }! : at + 1)
            } else {
                let order = MeetingKind.order
                let place = order.firstIndex(of: line.section) ?? order.count
                let at = result.firstIndex { (order.firstIndex(of: $0.section) ?? order.count) > place } ?? result.count
                result.insert(line, at: at)
            }
        }
        return result
    }

    /// The notes with people called what they are called now, or nil when a
    /// name alone does not settle it: a line that was said by somebody else
    /// than before has to be judged again.
    static func renamed(_ lines: [NoteLine], voice: (_ segment: String) -> String? = { _ in nil }, name: (_ segment: String) -> String?) -> [NoteLine]? {
        // Another voice is not another name for the same one.
        for line in lines {
            for (segment, speaker) in line.voices ?? [:] where voice(segment) != speaker { return nil }
        }
        var names: [String: String] = [:]
        for line in lines {
            for (segment, old) in line.said ?? [:] {
                guard let new = name(segment) else { return nil }
                if let known = names[old], known != new { return nil }
                names[old] = new
            }
        }
        let changed = names.filter { $0.key != $0.value }
        // "Someone" is no name that could be put in the place of another.
        guard !changed.keys.contains(SearchIndex.Person.someone), !changed.values.contains(SearchIndex.Person.someone) else { return nil }
        guard !changed.isEmpty else { return lines }
        return lines.map { line in
            // What the user typed during the meeting stays word for word.
            var line = line.state == .own ? line : swapped(line, changed)
            line.said = line.said?.mapValues { names[$0] ?? $0 }
            return line
        }
    }

    /// One pass over all names, so two people who swap theirs do not become one.
    static func swapped(_ line: NoteLine, _ names: [String: String]) -> NoteLine {
        let pattern = names.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        guard !names.isEmpty, let find = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])(\(pattern))(?![\\p{L}\\p{N}])") else { return line }
        func swap(_ text: String) -> String {
            var result = text
            for match in find.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let range = Range(match.range, in: text), let new = names[String(text[range])] else { continue }
                result.replaceSubrange(range, with: new)
            }
            return result
        }
        var line = line
        line.text = swap(line.text)
        line.original = line.original.map(swap)
        return line
    }
}

// MARK: Storage

extension Store {
    static let meetingSideSchema = """
        CREATE TABLE IF NOT EXISTS meeting_side (
            meeting_id TEXT PRIMARY KEY,
            data_enc BLOB NOT NULL
        );
        CREATE TRIGGER IF NOT EXISTS meeting_side_gone AFTER DELETE ON meeting
        WHEN NOT EXISTS (SELECT 1 FROM meeting WHERE id = OLD.id)
        BEGIN DELETE FROM meeting_side WHERE meeting_id = OLD.id; END;
        """

    func reloadMeetingSides() throws {
        let vault = self.vault
        var sides: [String: MeetingSide] = [:]
        _ = try db.query("SELECT meeting_id, data_enc FROM meeting_side") { row in
            guard let id = row.text(0), let blob = row.blob(1), let data = try? vault.open(blob, context: id + ":meeting-side"),
                let side = try? JSONDecoder().decode(MeetingSide.self, from: data)
            else { return }
            sides[id] = side
        }
        meetingSides = sides
        for index in meetings.indices where !meetings[index].unreadable {
            guard let beside = sides[meetings[index].id]?.beside, beside != MeetingSide.Beside(meetings[index].details) else { continue }
            beside.put(into: &meetings[index].details)
        }
        for (id, side) in sides { takeOtherNotes(id, side) }
    }

    /// Notes that were written since by a version that knows nothing of
    /// lines, such as 0.3.0: they are the ones that count, together with what
    /// the user typed or changed in the lines from before.
    private func takeOtherNotes(_ id: String, _ side: MeetingSide) {
        guard let old = side.lines, let shownAs = side.shownAs, let notes = meeting(id)?.details.notes, MeetingSide.digest(notes) != shownAs,
            MeetingSide.text(old, length: side.length ?? .usual) != notes
        else { return }
        let typed = old.filter { $0.state == .own }
        let fresh = typed + MeetingSide.lines(from: notes).filter { typed.isEmpty || $0.section != MeetingKind.own }
        let lines = MeetingSide.merged(fresh, keeping: old)
        guard let text = MeetingSide.text(lines, length: side.length ?? .usual),
            updateSide(id, { ($0.lines, $0.shownAs) = (lines, MeetingSide.digest(text)) })
        else { return }
        updateMeeting(id) { $0.details.notes = text }
    }

    /// Called with every change to a meeting, in the same transaction.
    func keepBeside(_ meeting: Meeting) throws -> MeetingSide? {
        let beside = MeetingSide.Beside(meeting.details)
        var side = side(meeting.id)
        guard side.beside != beside, side.beside != nil || beside != MeetingSide.Beside(.init()) else { return nil }
        side.beside = beside
        try persist(side, of: meeting.id)
        return side
    }

    private func persist(_ side: MeetingSide, of id: String) throws {
        let sealed = try vault.seal(try JSONEncoder().encode(side), context: id + ":meeting-side")
        try db.run("INSERT OR REPLACE INTO meeting_side (meeting_id, data_enc) VALUES (?,?)", [.text(id), .blob(sealed)])
    }

    func side(_ id: String) -> MeetingSide { meetingSides[id] ?? MeetingSide() }

    /// Applies a change and commits it to disk before returning. False when it could not be saved.
    @discardableResult
    func updateSide(_ id: String, _ mutate: (inout MeetingSide) -> Void) -> Bool {
        guard meeting(id) != nil else { return false }
        let before = side(id)
        var side = before
        mutate(&side)
        guard side != before else { return true }
        do {
            try persist(side, of: id)
            meetingSides[id] = side
            return true
        } catch {
            NSLog("Sotto: could not save a meeting's notes (%@)", String(describing: type(of: error)))
            return false
        }
    }
}
