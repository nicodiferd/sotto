import Foundation

/// Notes with everything around them: which kind of meeting, what the user
/// typed or changed, what was known before, and the lines each note rests on.
extension MeetingController {
    // MARK: Writing

    /// Writes the notes in checked steps with the large model. False when there is no
    /// room for it now, and nothing was written. Throws `CallBegan` when a call takes over.
    func writeCheckedNotes(_ id: String, with large: NotesModel.Choice) async throws -> Bool {
        guard let meeting = store.meeting(id) else { return true }
        let segments = store.segments(of: id)
        let request = notesRequest(meeting, segments)
        await notesModel.take()
        let result: NotesWriter.Result
        do {
            guard let tuning = await notesModel.prepareLarge(large) else {
                await notesModel.done()
                return false
            }
            result = try await NotesWriter.write(request, tuning: tuning, model: notesModel) { step in
                await MainActor.run { if self.working[id] != nil { self.setWorking(id, step) } }
            }
        } catch {
            await notesModel.done()
            throw error
        }
        let model = await notesModel.modelID
        await notesModel.done()
        // Deleted, or changed by the user, while the model was writing.
        guard let now = store.meeting(id) else { return true }
        let fresh = Self.noteLines(result.rows, request) { now.name(for: $0) == SearchIndex.Person.someone ? $0 : self.shownName(now, $0) }
        // Nothing but maybes is no notes: what is there stays.
        guard MeetingSide.text(fresh.filter { $0.state != .own }, length: request.length) != nil else { throw NothingCertain() }
        let places = Self.places((store.side(id).lines ?? []) + fresh, request)
        store.updateSide(id) { side in
            let old = side.lines ?? []
            if settings.isOn(.meetingKinds), !old.isEmpty, let kind = side.kind, kind != request.kind {
                Self.keep(NotesVersion(kind: kind, length: side.length ?? .usual, lines: old, model: now.details.notesModel, writtenAt: Date()), in: &side)
            }
            side.lines = settings.isOn(.editNotes) ? MeetingSide.merged(fresh, keeping: old, places: places) : fresh
            side.kind = request.kind
            side.length = request.length
            (side.isDraft, side.draftTries, side.triedInVain) = (nil, nil, nil)
            side.unread = result.unread.isEmpty ? nil : result.unread.compactMap { range in
                let lines = request.lines.filter { range.contains($0.number) }
                guard let first = lines.first, let last = lines.last else { return nil }
                return Meeting.Spot(track: 0, start: first.start, end: last.start)
            }
        }
        showNotes(id, model: model)
        keepTicks(id, request)
        notesAreCurrent(id)
        if settings.isOn(.notesTitle), let title = result.title { useTitle(id, title) }
        return true
    }

    /// The model found nothing that it can stand by.
    struct NothingCertain: LocalizedError {
        var errorDescription: String? { "Nothing in this meeting could be written down with certainty." }
    }

    /// Where in the transcript lines without sources come from, by the id of the line: only to
    /// tell whether a new line in other words is one the owner has changed or taken out.
    private static func places(_ lines: [NoteLine], _ request: NotesWriter.Request) -> [String: [String]] {
        guard lines.contains(where: { $0.state == .hidden || $0.state == .edited }) else { return [:] }
        return Dictionary(lines.filter { $0.sources.isEmpty && $0.state != .own && $0.section == MeetingKind.tasks }.map { ($0.id, TodoFinder.place($0.original ?? $0.text, isTask: true, request)) }, uniquingKeysWith: { first, _ in first })
    }

    /// A task that was ticked off and has another verb now is still ticked off.
    private func keepTicks(_ id: String, _ request: NotesWriter.Request) {
        guard let meeting = store.meeting(id), let done = meeting.details.done?.filter({ $0.line == nil }), !done.isEmpty else { return }
        let rows = TodoFinder.taskRows(meeting.details.notes ?? "")
        let known = rows.map { tick(id, $0) }
        let open = rows.indices.filter { known[$0] == nil }.map { rows[$0] }
        for old in done where !known.contains(old) {
            let place = Set(TodoFinder.place("\(old.who): \(old.text)", isTask: true, request))
            let same = open.filter { row in
                guard let new = task(row), SearchText.nameKey(new.who) == SearchText.nameKey(old.who), TodoText.isOtherVerb(old.text, new.what) else { return false }
                let sources = store.side(id).lines?.first { $0.section == MeetingKind.tasks && $0.text == row }?.sources ?? []
                return !place.isDisjoint(with: sources.isEmpty ? TodoFinder.place(row, isTask: true, request) : sources)
            }
            guard same.count == 1, let new = task(same[0]) else { continue }
            store.updateMeeting(id) { meeting in
                guard let at = meeting.details.done?.firstIndex(of: old) else { return }
                meeting.details.done?[at].text = new.what
            }
        }
    }

    /// For the self test, which writes notes by hand.
    func keepTicksNow(_ id: String) { if let meeting = store.meeting(id) { keepTicks(id, notesRequest(meeting, store.segments(of: id))) } }

    /// Notes written the way 0.3 did it, as one text. That way knows nothing of
    /// single lines, but what the user typed, changed or took out stays.
    func takePlainNotes(_ id: String, _ notes: String, model: String?, missing: [Meeting.Spot] = []) {
        store.updateMeeting(id) {
            $0.details.notes = notes
            $0.details.notesModel = model
            $0.details.notesStale = nil
        }
        store.updateSide(id) { $0.unread = missing.isEmpty ? nil : missing }
        defer { notesAreCurrent(id) }
        let request = store.meeting(id).map { notesRequest($0, store.segments(of: id)) }
        defer { if let request { keepTicks(id, request) } }
        let side = store.side(id)
        guard side.lines != nil || side.own != nil else { return }
        var old = side.lines ?? []
        // Typed, and lost from the lines by an earlier version of this very step.
        for point in Self.points(side.own ?? "") where !old.contains(where: { $0.section == MeetingKind.own && ($0.text == point || $0.original == point) }) {
            old.append(NoteLine(id: UUID().uuidString, section: MeetingKind.own, text: point, state: .own))
        }
        let fresh = MeetingSide.lines(from: notes)
        let places = request.map { Self.places(old + fresh, $0) } ?? [:]
        store.updateSide(id) { $0.lines = old.contains(where: \.isUsers) ? MeetingSide.merged(fresh, keeping: old, places: places) : nil }
        showNotes(id, model: model)
    }

    /// Everything the notes are written from.
    func notesRequest(_ meeting: Meeting, _ segments: [MeetingSegment]) -> NotesWriter.Request {
        let side = store.side(meeting.id)
        let own = settings.isOn(.ownNotes) ? Self.points(side.own ?? "") : []
        var request = MeetingNotes.request(
            meeting, segments, terms: store.terms, me: settings.meetingName, kind: notesKind(meeting), length: notesLength(meeting.id), own: own)
        if settings.isOn(.meetingBackground) {
            request.background = background(meeting, request)
            request.lastTime = lastTime(meeting)
        }
        return request
    }

    /// Each typed line is a point of its own. Dashes in front are only layout.
    static func points(_ typed: String) -> [String] {
        typed.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .map { line in ["- ", "* ", "\u{2022} "].first { line.hasPrefix($0) }.map { String(line.dropFirst($0.count)) } ?? line }
            .filter { !$0.isEmpty }
    }

    static func noteLines(_ rows: [NotesWriter.Written], _ request: NotesWriter.Request, name: (String) -> String) -> [NoteLine] {
        let lines = Dictionary(request.lines.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.map { row in
            let sources = row.lines.compactMap { lines[$0] }
            return NoteLine(
                id: UUID().uuidString, section: row.section, text: row.text, state: row.isOwn ? .own : row.isUnsure ? .unsure : .written, sources: sources.flatMap(\.segments),
                start: sources.first?.start, said: Dictionary(sources.flatMap { line in line.segments.map { ($0, line.speaker) } }, uniquingKeysWith: { first, _ in first }),
                voices: Dictionary(sources.flatMap { line in line.segments.compactMap { id in line.voice.map { (id, $0) } } }, uniquingKeysWith: { first, _ in first }),
                isMinor: row.isMinor ? true : nil)
        }
    }

    /// Puts the lines into the text that search, answers, the person page and
    /// every copy read. Nothing else writes that text while lines are kept.
    func showNotes(_ id: String, model: String? = nil) {
        let side = store.side(id)
        guard let lines = side.lines else { return }
        store.updateMeeting(id) {
            $0.details.notes = MeetingSide.text(lines, length: side.length ?? .usual)
            if let model { $0.details.notesModel = model }
        }
        let shown = store.meeting(id)?.details.notes.map(MeetingSide.digest)
        store.updateSide(id) { $0.shownAs = shown }
    }

    /// The notes say what the transcript says now.
    private func notesAreCurrent(_ id: String) {
        store.updateMeeting(id) { $0.details.notesStale = nil }
        guard let meeting = store.meeting(id) else { return }
        store.updateSide(id) { $0.names = names(meeting) }
    }

    /// What everybody is called right now, by speaker.
    private func names(_ meeting: Meeting) -> [String: String] {
        Dictionary(Set(store.segments(of: meeting.id).map(\.speaker)).map { ($0, shownName(meeting, $0)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Lines the user changed or took out keep up with a name also when the
    /// notes are written again, or the same task would come back under the new one.
    func renameUsersLines(_ id: String) {
        guard let meeting = store.meeting(id), let lines = store.side(id).lines, let before = store.side(id).names else { return }
        let now = names(meeting)
        var changed: [String: String] = [:]
        for (speaker, old) in before {
            guard let new = now[speaker], new != old, old != SearchIndex.Person.someone, new != SearchIndex.Person.someone else { continue }
            // One old name for two voices that now have two: nobody knows whose line it was.
            if let known = changed[old], known != new { return }
            if before.contains(where: { $0.key != speaker && $0.value == old && now[$0.key] == old }) { return }
            changed[old] = new
        }
        guard !changed.isEmpty else { return }
        store.updateSide(id) {
            $0.lines = lines.map { $0.state == .edited || $0.state == .hidden ? MeetingSide.swapped($0, changed) : $0 }
            $0.names = now
        }
    }

    /// As the notes call a voice: the user by the name from Settings.
    func shownName(_ meeting: Meeting, _ speaker: String) -> String {
        let own = settings.meetingName.trimmingCharacters(in: .whitespaces)
        return speaker == MeetingSegment.me && !own.isEmpty && meeting.details.speakerNames[speaker] == nil ? own : meeting.name(for: speaker)
    }

    /// A name changed: puts the new one into the notes without asking the
    /// model. False when somebody else said a line than before, which has to be judged again.
    func renameNoteLines(_ id: String) -> Bool {
        guard settings.isOn(.editNotes), let meeting = store.meeting(id), let lines = store.side(id).lines,
            lines.contains(where: { $0.said?.isEmpty == false })
        else { return false }
        let speakers = Dictionary(meeting.marked(store.segments(of: id)).map { ($0.id, $0.speaker) }, uniquingKeysWith: { first, _ in first })
        guard let renamed = MeetingSide.renamed(lines, voice: { speakers[$0] }, name: { speakers[$0].map { shownName(meeting, $0) } }) else { return false }
        store.updateSide(id) { $0.lines = renamed }
        showNotes(id)
        notesAreCurrent(id)
        return true
    }

    // MARK: Changes by hand

    /// Lines for notes from before lines were kept.
    private func ensureLines(_ id: String) {
        guard store.side(id).lines == nil, let notes = store.meeting(id)?.details.notes else { return }
        store.updateSide(id) { $0.lines = MeetingSide.lines(from: notes) }
    }

    /// The lines as the page shows them, also for older notes.
    func noteLines(_ meeting: Meeting) -> [NoteLine] {
        if let lines = store.side(meeting.id).lines { return lines }
        // Stable ids: these are made again on every look until the first edit.
        return MeetingSide.lines(from: meeting.details.notes ?? "").enumerated().map { index, line in
            var line = line
            line.id = "old-\(index)"
            return line
        }
    }

    private func changeNotes(_ id: String, _ change: (inout [NoteLine]) -> Void) {
        recognizeExport(id)
        let isOld = store.side(id).lines == nil
        ensureLines(id)
        store.updateSide(id) { side in
            var lines = side.lines ?? []
            if isOld { for index in lines.indices { lines[index].id = "old-\(index)" } }
            change(&lines)
            if isOld { for index in lines.indices where lines[index].id.hasPrefix("old-") { lines[index].id = UUID().uuidString } }
            side.lines = lines
            if side.names == nil, let meeting = store.meeting(id) { side.names = names(meeting) }
        }
        showNotes(id)
        exportMarkdown(id)
        backups.scheduleSoon()
    }

    /// Notes without saved lines number them, so the same number can be another line after a rewrite.
    static func isSame(_ line: NoteLine, _ id: String, _ was: String?) -> Bool { line.id == id && (was == nil || line.text == was || !id.hasPrefix("old-")) }

    /// The user's own wording for a line. Empty takes the line out.
    /// When the notes were written again meanwhile, the line is gone and the wording is added to its section.
    func editNote(_ id: String, _ line: String, _ text: String, in section: String? = nil, was: String? = nil) {
        let text = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if let section, !noteLines(id).contains(where: { Self.isSame($0, line, was) }) { return addNote(id, section, text) }
        guard !text.isEmpty else { return hideNote(id, line) }
        guard noteLines(id).first(where: { $0.id == line })?.text != text else { return }
        let ticked = tickedTask(id, line)
        changeNotes(id) { lines in
            guard let at = lines.firstIndex(where: { $0.id == line }) else { return }
            if lines[at].state != .edited { lines[at].original = lines[at].text }
            lines[at].text = text
            lines[at].state = .edited
        }
        // A tick stays with its line, also when that says something else now.
        if let ticked, let task = task(text) {
            store.updateMeeting(id) { meeting in
                guard let at = meeting.details.done?.firstIndex(of: ticked) else { return }
                meeting.details.done?[at].text = task.what
                meeting.details.done?[at].who = task.who
            }
        }
    }

    func hideNote(_ id: String, _ line: String) {
        changeNotes(id) { lines in
            guard let at = lines.firstIndex(where: { $0.id == line }) else { return }
            // One the user added is simply gone.
            if lines[at].state == .edited, lines[at].original == nil, lines[at].sources.isEmpty { lines.remove(at: at) } else {
                lines[at].hiddenFrom = lines[at].state
                lines[at].state = .hidden
            }
        }
    }

    /// The user looked at a doubtful line and says it is right.
    func keepNote(_ id: String, _ line: String) {
        changeNotes(id) { lines in
            guard let at = lines.firstIndex(where: { $0.id == line }) else { return }
            var kept = lines.remove(at: at)
            kept.original = kept.text
            kept.state = .edited
            let order = MeetingKind.order
            let place = order.firstIndex(of: kept.section) ?? order.count
            let last = lines.lastIndex { $0.section == kept.section && $0.isShown }
            lines.insert(kept, at: last.map { $0 + 1 } ?? lines.firstIndex { !$0.isShown || (order.firstIndex(of: $0.section) ?? order.count) > place } ?? lines.count)
        }
    }

    func showHiddenNotes(_ id: String) {
        changeNotes(id) { lines in
            for at in lines.indices where lines[at].state == .hidden { lines[at].state = lines[at].hiddenFrom ?? (lines[at].original != nil ? .edited : lines[at].section == MeetingKind.own ? .own : .written)
                lines[at].hiddenFrom = nil }
        }
    }

    func addNote(_ id: String, _ section: String, _ text: String) {
        let text = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        changeNotes(id) { lines in
            let line = NoteLine(id: UUID().uuidString, section: section, text: text, state: .edited)
            if let at = lines.lastIndex(where: { $0.section == section }) {
                lines.insert(line, at: at + 1)
            } else {
                let order = MeetingKind.order
                let place = order.firstIndex(of: section) ?? order.count
                lines.insert(line, at: lines.firstIndex { (order.firstIndex(of: $0.section) ?? order.count) > place } ?? lines.count)
            }
        }
    }

    private func noteLines(_ id: String) -> [NoteLine] { store.meeting(id).map(noteLines) ?? [] }

    // MARK: Ticks

    /// "Dana: send the contract" as who and what, the way the person page reads it.
    func task(_ text: String) -> (who: String, what: String)? {
        guard let colon = text.firstIndex(of: ":"), text.distance(from: text.startIndex, to: colon) <= 60 else { return nil }
        let who = PersonPage.owners(String(text[..<colon])).first ?? ""
        let what = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return who.isEmpty || what.isEmpty ? nil : (who, what)
    }

    private func tickedTask(_ id: String, _ line: String) -> DoneTask? {
        guard let note = noteLines(id).first(where: { $0.id == line }), note.section == MeetingKind.tasks else { return nil }
        return tick(id, note.text)
    }

    /// The tick of a task in the notes: the very one the person page shows.
    func tick(_ id: String, _ text: String) -> DoneTask? {
        guard let task = task(text), let meeting = store.meeting(id), let done = meeting.details.done else { return nil }
        let speaker = speaker(named: task.who, meeting)
        return done.first { $0.line == nil && $0.text == task.what && (SearchText.nameKey($0.who) == SearchText.nameKey(task.who) || ($0.speaker != nil && $0.speaker == speaker)) }
            ?? done.first { $0.line == nil && $0.matches(task.what) && (SearchText.nameKey($0.who) == SearchText.nameKey(task.who) || ($0.speaker != nil && $0.speaker == speaker)) }
    }

    func setTick(_ id: String, _ text: String, _ isDone: Bool) {
        guard let task = task(text), let meeting = store.meeting(id) else { return }
        let old = tick(id, text)
        store.setDone(
            isDone,
            PersonPage.Task(
                id: "\(id)/note", text: task.what, who: task.who, origin: .notes, date: meeting.createdAt, title: meeting.title, meetingID: id, hit: nil, done: old,
                speaker: speaker(named: task.who, meeting)))
    }

    /// The one voice with this name, as the person page finds it.
    private func speaker(named name: String, _ meeting: Meeting) -> String? {
        let key = SearchText.nameKey(name)
        let speakers = Set(store.segments(of: meeting.id).map(\.speaker)).filter {
            SearchText.nameKey(shownName(meeting, $0)) == key || SearchText.nameKey(meeting.name(for: $0)) == key
        }
        return speakers.count == 1 ? speakers.first : nil
    }

    // MARK: Kinds and length

    func notesLength(_ id: String) -> NotesLength { store.side(id).length ?? settings[.notesLength] }

    func setNotesLength(_ id: String, _ length: NotesLength) {
        settings[.notesLength] = length
        recognizeExport(id)
        store.updateSide(id) { $0.length = length }
        showNotes(id)
        exportMarkdown(id)
    }

    /// The kind chosen for this meeting, or last time for the same title or series.
    func notesKind(_ meeting: Meeting) -> MeetingKind {
        guard settings.isOn(.checkedNotes), settings.isOn(.meetingKinds) else { return .general }
        if let kind = store.side(meeting.id).kind { return kind }
        // The newest one of the same series, or else with the same title. It is
        // looked up in the sealed history, so nothing about whom the user meets
        // is in the settings, and it goes away with that meeting.
        let earlier = store.meetings.filter { $0.id != meeting.id }.sorted { $0.createdAt > $1.createdAt }
        if let series = store.side(meeting.id).series,
            let kind = earlier.lazy.map({ self.store.side($0.id) }).first(where: { $0.series == series && $0.kind != nil })?.kind { return kind }
        guard let title = Self.seriesTitle(meeting) else { return .general }
        return earlier.lazy.filter { Self.seriesTitle($0) == title }.compactMap { self.store.side($0.id).kind }.first ?? .general
    }

    /// The title without its numbers: "Standup 12" is "Standup 13".
    static func seriesTitle(_ meeting: Meeting) -> String? {
        guard !meeting.details.autoTitle else {
            // Without a title of its own, the same single person counts.
            return meeting.details.people.count == 1 ? "with " + SearchText.nameKey(meeting.details.people[0]) : nil
        }
        let words = SearchText.tokens(meeting.title).filter { !$0.joined }.map(\.text).filter { !$0.contains(where: \.isNumber) }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// Another kind for a meeting: a version that is there already comes back
    /// at once, a new one is written.
    func setKind(_ id: String, _ kind: MeetingKind) {
        guard let meeting = store.meeting(id), working[id] == nil else { return }
        let side = store.side(id)
        guard notesKind(meeting) != kind || side.kind == nil else { return }
        if let lines = side.lines, !lines.isEmpty, let at = side.earlier?.firstIndex(where: { $0.kind == kind }) {
            recognizeExport(id)
            let version = side.earlier![at]
            store.updateSide(id) {
                $0.earlier?.remove(at: at)
                Self.keep(NotesVersion(kind: $0.kind ?? .general, length: $0.length ?? .usual, lines: lines, model: meeting.details.notesModel, writtenAt: Date()), in: &$0)
                // What the user typed or changed since is in every version.
                $0.lines = MeetingSide.merged(version.lines, keeping: lines)
                $0.kind = kind
            }
            // People may have been named since that version was written.
            if !renameNoteLines(id) {
                showNotes(id, model: version.model)
                // Somebody else said a line since: this version may give a task to the wrong person.
                if version.lines.contains(where: { $0.said?.isEmpty == false }) {
                    store.updateMeeting(id) { $0.details.notesStale = true }
                    if isNotesModelReady { rewriteNotes(id) }
                }
            }
            exportMarkdown(id)
        } else {
            if let lines = side.lines, !lines.isEmpty {
                store.updateSide(id) {
                    Self.keep(NotesVersion(kind: $0.kind ?? .general, length: $0.length ?? .usual, lines: lines, model: meeting.details.notesModel, writtenAt: Date()), in: &$0)
                }
            }
            store.updateSide(id) { $0.kind = kind }
            if meeting.status == .done { rewriteNotes(id) }
        }
    }

    /// One version for each kind, the newest first.
    private static func keep(_ version: NotesVersion, in side: inout MeetingSide) {
        var earlier = (side.earlier ?? []).filter { $0.kind != version.kind }
        earlier.insert(version, at: 0)
        side.earlier = Array(earlier.prefix(MeetingKind.allCases.count))
    }

    // MARK: What was known before

    /// Keeps what the calendar says about a meeting that is being recorded.
    func setInvitation(_ id: String, _ known: CalendarMeeting) {
        guard settings.isOn(.meetingBackground) || settings.isOn(.meetingKinds) else { return }
        store.updateSide(id) {
            $0.agenda = known.agenda.isEmpty ? nil : known.agenda
            $0.series = known.series
        }
    }

    private func background(_ meeting: Meeting, _ request: NotesWriter.Request) -> [String] {
        var rows: [String] = []
        if let agenda = store.side(meeting.id).agenda, !agenda.isEmpty { rows.append("From the invitation: \(agenda)") }
        // Only who and what comes up here.
        let said = Set(request.lines.flatMap { SearchText.tokens($0.text + " " + $0.speaker).map(\.text) })
        let known = store.terms.filter { term in
            guard term.enabled, !term.note.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            let words = SearchText.tokens(term.text).filter { !$0.joined }.map(\.text)
            return !words.isEmpty && words.allSatisfy(said.contains) && !(words.count == 1 && English.isOrdinary(words[0]) && term.kind != .person)
        }
        rows += known.prefix(12).map { "\($0.text): \($0.note.prefix(120))" }
        return rows
    }

    /// The meeting before this one with the same series, title or people.
    func earlierMeeting(_ meeting: Meeting) -> Meeting? {
        let series = store.side(meeting.id).series
        let title = Self.seriesTitle(meeting)
        let people = Set(meeting.details.people.map(SearchText.nameKey))
        return store.meetings.filter { $0.createdAt < meeting.createdAt && $0.id != meeting.id && !$0.unreadable && $0.details.notes != nil && meeting.createdAt.timeIntervalSince($0.createdAt) < 60 * 86_400 }
            .sorted { $0.createdAt > $1.createdAt }
            .first { other in
                if let series, store.side(other.id).series == series { return true }
                if let title, Self.seriesTitle(other) == title { return true }
                return !people.isEmpty && Set(other.details.people.map(SearchText.nameKey)) == people
            }
    }

    private func lastTime(_ meeting: Meeting) -> [String] {
        guard let before = earlierMeeting(meeting) else { return [] }
        var section = ""
        var open: [String] = []
        for line in MeetingNotes.lines(before.details.notes ?? "") {
            switch line {
            case .heading(let title): section = title.lowercased()
            case .bullet(let text), .text(let text):
                if section == "action items", tick(before.id, text) == nil { open.append(text) }
                if section == "open questions" { open.append(text) }
                // Still open the time before, too.
                if section == MeetingKind.lastTime.lowercased(), let end = [" (still open)", " (came up again)"].first(where: text.hasSuffix) { open.append(String(text.dropLast(end.count))) }
            }
        }
        return Array(open.prefix(8))
    }

    // MARK: Title

    /// A title nobody typed: what it was about when that is known, and who was there.
    func automaticTitle(_ meeting: Meeting) -> String {
        guard settings.isOn(.notesTitle), let subject = store.side(meeting.id).subject else { return Meeting.title(with: meeting.details.people, at: meeting.createdAt) }
        let people = meeting.details.people
        switch people.count {
        case 0: return subject
        case 1: return "\(subject), with \(people[0])"
        case 2: return "\(subject), with \(people[0]) and \(people[1])"
        default: return "\(subject), with \(people[0]) and \(people.count - 1) others"
        }
    }

    /// Never for a title that was typed or came from the calendar.
    private func useTitle(_ id: String, _ subject: String) {
        guard store.meeting(id)?.details.autoTitle == true else { return }
        store.updateSide(id) { $0.subject = subject }
        store.updateMeeting(id) { if $0.details.autoTitle { $0.details.title = automaticTitle($0) } }
    }
}
