import Foundation

/// How good the list of things to do is. No model runs: the notes are the ones
/// `--bench notes` wrote and kept.
///
///     --selftest --bench todo --step said [--show]        what was said, 4.0 against 4.1, all AMI meetings
///     --selftest --bench todo --step notes --runs a,b [--show]
///                                                         which tasks of these notes are certain
///
/// Everybody in a meeting is the owner once, so that there is enough to read.
@MainActor
enum TodoBench {
    static func run() async -> Int32 {
        (SelfTest.argument(after: "--step") ?? "said") == "notes" ? notes() : said()
    }

    private static func covers(_ human: NotesBench.Human, _ start: Double, _ end: Double) -> Bool {
        human.spans.contains { $0.count == 2 && start < $0[1] + 1 && end > $0[0] - 1 }
    }

    private static func said() -> Int32 {
        let isShown = CommandLine.arguments.contains("--show")
        var lines: [String] = []
        for set in ["text", "dev", "test"] {
            let cases = NotesBench.cases(set, input: "words", every: true)
            var (before, after, mineBefore, mineAfter, wanted, coveredBefore, coveredAfter, most) = (0, 0, 0, 0, 0, 0, 0, 0)
            for one in cases {
                let spoken = one.meeting.marked(one.segments).spoken
                let byID = Dictionary(spoken.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let old = spoken.filter { PersonPage.isPromise($0.text) }
                var new: [MeetingSegment] = []
                for speaker in Set(spoken.map(\.speaker)).sorted() {
                    let found = TaskTalk.find(spoken.map { .init(id: $0.id, isMine: $0.speaker == speaker, text: $0.text) })
                    after += found.count
                    if speaker == MeetingSegment.me { mineAfter += found.count; most = max(most, found.count) }
                    for task in found {
                        guard let line = byID[task.lines[0]] else { continue }
                        new.append(line)
                        lines.append("\(one.actions.contains { covers($0, line.start, line.end) } ? "human" : "     ")  \(task.text)  <- \(task.quote)")
                    }
                }
                before += old.count
                mineBefore += old.filter { $0.speaker == MeetingSegment.me }.count
                wanted += one.actions.count
                coveredBefore += one.actions.filter { action in old.contains { covers(action, $0.start, $0.end) } }.count
                coveredAfter += one.actions.filter { action in new.contains { covers(action, $0.start, $0.end) } }.count
            }
            print("\(set): \(cases.count) meetings. For the owner 4.0 \(mineBefore), 4.1 \(mineAfter) (at most \(most) in one). For everybody \(before) and \(after). Human tasks with such a line: \(coveredBefore) and \(coveredAfter) of \(wanted)")
        }
        if isShown { lines.forEach { print($0) } }
        return 0
    }

    private static func notes() -> Int32 {
        let isShown = CommandLine.arguments.contains("--show")
        for name in (SelfTest.argument(after: "--runs") ?? "test-old-q4").split(separator: ",").map(String.init) {
            guard let data = try? Data(contentsOf: NotesBench.root.appendingPathComponent("runs/\(name).json")), let run = try? JSONDecoder().decode(NotesBench.Run.self, from: data) else {
                print("no run \(name)")
                return 1
            }
            let cases = Dictionary(uniqueKeysWithValues: NotesBench.cases(run.set, input: run.input, every: true).map { ($0.id, $0) })
            var (all, sure, wanted, maybe, found, mine, mineSure, seconds) = (0, 0, 0, 0, 0, 0, 0, 0.0)
            var shown: [String] = []
            for entry in run.entries {
                guard let one = cases[entry.id] else { continue }
                let request = MeetingNotes.request(one.meeting, one.segments, terms: [])
                let byID = Dictionary(one.segments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                var (held, near) = ([MeetingSegment](), [MeetingSegment]())
                for speaker in Set(one.segments.map(\.speaker)) {
                    near += TaskTalk.find(one.meeting.marked(one.segments).spoken.map { .init(id: $0.id, isMine: $0.speaker == speaker, text: $0.text) }).flatMap(\.lines).compactMap { byID[$0] }
                }
                for row in entry.rows where row.section == MeetingKind.tasks && row.isUnsure != true {
                    guard let colon = row.text.firstIndex(of: ":") else { continue }
                    let who = String(row.text[..<colon])
                    let what = row.text[row.text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    all += 1
                    // Where a maybe comes from is only known by its words.
                    let numbers = NotesWriter.closest(.init(kind: .task, who: who, text: what, lines: []), request.lines)
                    near += request.lines.filter { numbers.contains($0.number) }.flatMap(\.segments).compactMap { byID[$0] }
                    if who == SearchItem.me { mine += 1 }
                    let started = Date()
                    let lines = TodoFinder.backing(what, who, request, sources: request.lines.filter { row.starts.contains($0.start) }.flatMap(\.segments))
                    seconds += Date().timeIntervalSince(started)
                    if let lines {
                        sure += 1
                        if who == SearchItem.me { mineSure += 1 }
                        held += lines.compactMap { byID[$0] }
                    }
                    let shownLines = (lines ?? []).compactMap { byID[$0] }.map { "\(one.meeting.name(for: $0.speaker)): \($0.text)" }
                    shown.append("\(lines == nil ? "maybe  " : "CERTAIN") \(entry.id)  \(row.text)" + shownLines.map { "\n            \($0)" }.joined())
                }
                wanted += one.actions.count
                maybe += one.actions.filter { action in near.contains { covers(action, $0.start, $0.end) } }.count
                found += one.actions.filter { action in held.contains { covers(action, $0.start, $0.end) } }.count
            }
            print("\(name): \(run.entries.count) meetings, \(all) tasks in the notes, \(sure) certain. For the owner \(mine) and \(mineSure). Human tasks with a certain one: \(found), with at least a maybe \(maybe), of \(wanted). \(all == 0 ? 0 : Int(seconds * 1000 / Double(all))) ms each")
            if isShown { shown.sorted().forEach { print($0) } }
        }
        return 0
    }
}
