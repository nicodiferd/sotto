import Foundation

/// What is dictated while a meeting runs is meant for another window, not for
/// the meeting. Its lines are kept, and left out of the transcript, the notes,
/// search and answers until the user brings them back.
extension MeetingController {
    func dictation(_ recorded: DictationController.Recorded, now: Date = Date()) {
        guard let id = activeID, let started else {
            dictationBegan = nil
            return
        }
        switch recorded {
        case .began(let date): dictationBegan = date
        case .nothing: dictationBegan = nil
        case .dictated:
            guard let began = dictationBegan else { return }
            dictationBegan = nil
            // A little more on both sides: the key goes down before the first word and up after the last.
            let span = max(0, began.timeIntervalSince(started) - 0.4)...max(0.1, now.timeIntervalSince(started) + 0.4)
            // Saved: a line may only become text after a crash, or when the user tries again.
            store.updateSide(id) { $0.dictations = ($0.dictations ?? []) + [span] }
            markDictated(id)
        }
    }

    /// Marks lines at the microphone that lie in a dictation. A line that also
    /// has something said to the others stays: leaving out what was said is worse
    /// than keeping a dictation. Called again when lines arrive later.
    func markDictated(_ id: String) {
        guard settings.isOn(.dictationApart), let spans = store.side(id).dictations, !spans.isEmpty, let meeting = store.meeting(id) else { return }
        var known = Set(meeting.details.dictated ?? [])
        let kept = broughtBack[id] ?? []
        for line in store.segments(of: id) where line.track == .mic && !known.contains(line.id) && !kept.contains(line.id) {
            if Self.isDictated(line, spans) { known.insert(line.id) }
        }
        guard known != Set(meeting.details.dictated ?? []) else { return }
        store.updateMeeting(id) { $0.details.dictated = known.sorted() }
    }

    /// Once everything is text nothing is left to compare with them.
    func forgetDictations(_ id: String) {
        guard store.meeting(id)?.details.missed == nil else { return }
        store.updateSide(id) { $0.dictations = nil }
    }

    static func isDictated(_ line: MeetingSegment, _ spans: [ClosedRange<Double>]) -> Bool {
        let length = max(0.1, line.end - line.start)
        let inside = spans.reduce(0.0) { $0 + max(0, min($1.upperBound, line.end) - max($1.lowerBound, line.start)) }
        return inside / length >= 0.9
    }

    /// The user wants these lines in the meeting after all.
    func bringBack(_ id: String, _ lines: [String]) {
        recognizeExport(id)
        broughtBack[id, default: []].formUnion(lines)
        store.updateMeeting(id) {
            let left = ($0.details.dictated ?? []).filter { !lines.contains($0) }
            $0.details.dictated = left.isEmpty ? nil : left
        }
        exportMarkdown(id)
    }

    /// The lines left out, joined where nothing else was said between them.
    func dictated(_ meeting: Meeting) -> [MeetingSegment] {
        guard let ids = meeting.details.dictated, !ids.isEmpty else { return [] }
        return store.segments(of: meeting.id).filter { ids.contains($0.id) && !$0.echo }
    }

    /// For the lines as the live names cut them: a piece of a dictated line is dictated too.
    func withoutDictated(_ meeting: Meeting, _ lines: [MeetingSegment]) -> [MeetingSegment] {
        let hidden = dictated(meeting)
        guard !hidden.isEmpty else { return lines }
        return lines.filter { line in
            line.track != .mic || !hidden.contains { $0.id == line.id || ($0.start - 0.01 <= line.start && line.end <= $0.end + 0.01) }
        }
    }
}
