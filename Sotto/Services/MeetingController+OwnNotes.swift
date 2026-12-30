import Foundation

/// What the user types during a meeting, and what they missed of it.
extension MeetingController {
    // MARK: My notes

    /// Saves while typing: at once after a pause, and at the latest every two
    /// seconds, so a crash costs a few words at most.
    func typeOwnNotes(_ id: String, _ text: String) {
        ownTyped[id] = text
        ownSave?.cancel()
        if Date().timeIntervalSince(ownSaved) >= 2 { return saveOwnNotes() }
        ownSave = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.saveOwnNotes()
        }
    }

    func ownNotes(_ id: String) -> String { ownTyped[id] ?? store.side(id).own ?? "" }

    func saveOwnNotes() {
        ownSave?.cancel()
        for (id, text) in ownTyped {
            guard store.meeting(id) != nil else { ownTyped[id] = nil; continue }
            // What could not be saved stays in memory for the next try.
            if store.updateSide(id, { $0.own = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text }) { ownTyped[id] = nil }
        }
        ownSaved = Date()
    }

    /// Before any model has a look: what was typed is in the notes, whatever comes after.
    func placeOwnNotes(_ id: String) {
        saveOwnNotes()
        guard settings.isOn(.ownNotes), let meeting = store.meeting(id), meeting.details.notes == nil, store.side(id).lines == nil else { return }
        let points = Self.points(store.side(id).own ?? "")
        guard !points.isEmpty else { return }
        store.updateSide(id) { $0.lines = points.map { NoteLine(id: UUID().uuidString, section: MeetingKind.own, text: $0, state: .own) } }
        showNotes(id)
    }

    // MARK: Catch me up

    struct CatchUp: Equatable {
        enum State: Equatable { case reading, ready, nothing, failed(String) }
        var meetingID: String
        var state: State
        var from: Double
        var to: Double
        var rows: [NoteLine] = []
    }

    static let catchUpLength = 600.0

    /// Says what the last ten minutes were about. The recording goes on, and nothing of this is saved.
    func catchMeUp() {
        guard let id = activeID, let meeting = store.meeting(id), let started, catchUp?.state != .reading else { return }
        let now = Date().timeIntervalSince(started)
        let from = max(0, now - Self.catchUpLength)
        let shown = shown(meeting)
        let lines = shown.segments.filter { $0.end > from }
        var request = MeetingNotes.request(shown.meeting, lines, terms: store.terms, me: settings.meetingName)
        request.date = meeting.createdAt
        // It has a title of its own on the screen.
        request.title = meeting.title
        guard request.lines.reduce(0, { $0 + $1.text.wordCount }) >= 20 else {
            catchUp = CatchUp(meetingID: id, state: .nothing, from: from, to: now)
            return
        }
        guard Practice.isOn || isNotesModelReady else {
            catchUp = CatchUp(meetingID: id, state: .failed("The polish model is not ready."), from: from, to: now)
            return
        }
        catchUp = CatchUp(meetingID: id, state: .reading, from: from, to: now)
        catching = Task { [weak self, catchUpModel] in
            do {
                _ = await catchUpModel.prepare("")
                let result = try await NotesWriter.write(request, model: catchUpModel)
                guard let self, self.catchUp?.meetingID == id else { return }
                let rows = Self.noteLines(result.rows.filter { !$0.isMinor && !$0.isUnsure }, request) { $0 }
                self.catchUp = CatchUp(meetingID: id, state: rows.isEmpty ? .nothing : .ready, from: from, to: now, rows: rows)
            } catch is CancellationError {
                return
            } catch {
                self?.catchUp = CatchUp(meetingID: id, state: .failed(error.localizedDescription), from: from, to: now)
            }
        }
    }

    func closeCatchUp() {
        catching?.cancel()
        catching = nil
        catchUp = nil
    }
}
