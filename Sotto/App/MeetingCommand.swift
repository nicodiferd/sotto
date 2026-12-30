import Foundation

/// `Sotto --meetings` reads recorded meetings from the terminal, then quits.
/// Read-only. Uses the real history and Keychain key, like a normal launch.
///
///     Sotto --meetings                        list meetings, newest first
///     Sotto --meetings --notes [id]           print a meeting's notes (the newest by default)
///     Sotto --meetings --transcript [id]      print its transcript with timestamps
///     Sotto --meetings --markdown [id]        print notes and transcript as one Markdown document
///     Sotto --meetings --todo                 print what is to do, late ones first
///     Sotto --meetings --draft-notes [id] [--with "Ana, Ben"]
///                                             write notes again and print them, saving nothing.
///                                             `--old` does it the way 0.3 did
///     Sotto --meetings --compare-voices [id]  who said what by the method up to 0.2 and by voice, side by
///                                             side, for a meeting whose recording is kept. Saves nothing
///
/// `id` is the start of a meeting id, as shown in the list.
@MainActor
enum MeetingCommand {
    static var isRequested: Bool { CommandLine.arguments.contains("--meetings") }

    private static func value(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count, !args[index + 1].hasPrefix("--")
        else { return nil }
        return args[index + 1]
    }

    static func run(model: AppModel) async -> Int32 {
        let store = model.store
        let args = CommandLine.arguments
        if args.contains("--todo") { return await todo(model) }
        let wantsNotes = args.contains("--notes")
        let wantsTranscript = args.contains("--transcript")
        let wantsDraft = args.contains("--draft-notes")
        let wantsMarkdown = args.contains("--markdown")
        let wantsComparison = args.contains("--compare-voices")
        guard wantsNotes || wantsTranscript || wantsDraft || wantsMarkdown || wantsComparison else {
            if store.meetings.isEmpty { print("No meetings yet.") }
            for meeting in store.meetings {
                let segments = store.segments(of: meeting.id)
                let words = segments.spoken.reduce(0) { $0 + $1.text.wordCount }
                let people = meeting.details.people.isEmpty ? "nobody named" : meeting.details.people.joined(separator: ", ")
                print(
                    "\(meeting.id.prefix(8))  \(meeting.createdAt.formatted(date: .abbreviated, time: .shortened))  "
                        + "\(formatDuration(meeting.duration))  \(meeting.status.rawValue)  \(meeting.title)  "
                        + "[with: \(people); \(words) words; notes: \(meeting.details.notes == nil ? "no" : "yes")]")
            }
            return 0
        }
        let prefix = (value(after: "--notes") ?? value(after: "--transcript") ?? value(after: "--draft-notes")
            ?? value(after: "--markdown") ?? value(after: "--compare-voices") ?? "")
            .uppercased()
        guard let meeting = store.meetings.first(where: { prefix.isEmpty || $0.id.hasPrefix(prefix) }) else {
            print("No meeting matches.")
            return 1
        }
        guard !meeting.unreadable else {
            print("This meeting cannot be read with the current key.")
            return 1
        }
        if wantsComparison {
            guard let report = await model.meetings.compareMethods(meeting.id) else {
                print("The recording of this meeting is no longer on this Mac, so there is nothing to listen to.")
                print("Settings, Meetings, Meeting recordings can keep it for the next ones.")
                return 1
            }
            print(report)
            return 0
        }
        if wantsMarkdown {
            print(model.meetings.markdown(meeting.id) ?? "")
            return 0
        }
        print(meeting.title)
        if wantsNotes { print("\n" + (meeting.details.notes ?? "(no notes)")) }
        if wantsTranscript { print("\n" + meeting.transcript(store.segments(of: meeting.id), timestamps: true)) }
        if wantsDraft {
            var draft = meeting
            if let people = value(after: "--with") { draft.details.people = Meeting.parsePeople(people) }
            await model.loadPolishModel()
            guard model.models.polish == .ready else {
                print("The polish model could not be loaded.")
                return 1
            }
            let material = MeetingNotes.material(
                draft, store.segments(of: meeting.id), terms: store.terms, me: model.settings.meetingName)
            let started = Date()
            do {
                // `--old` writes them the way 0.3 did, to compare the two.
                let notes: String
                if args.contains("--old") {
                    notes = try await MeetingNotes.write(material.turns, people: material.people) {
                        let answer = try await model.cleaner.answer(instructions: $0, prompt: $1, maxTokens: $2, timeout: $3)
                        return .init(text: answer.text, isCutOff: answer.isCutOff)
                    }.text
                } else {
                    let tuning = await model.meetings.notesModel.prepare(value(after: "--notes-model") ?? "")
                    let request = model.meetings.notesRequest(draft, store.segments(of: meeting.id))
                    notes = try await NotesWriter.write(request, tuning: tuning, model: model.meetings.notesModel).text
                }
                print("\n" + notes)
                print("\n(\(Int(Date().timeIntervalSince(started))) s, nothing saved)")
            } catch {
                print(error.localizedDescription)
                return 1
            }
        }
        return 0
    }

    private static func todo(_ model: AppModel) async -> Int32 {
        await model.todos.sync()
        guard model.todos.isReady else {
            print("The list is switched off.")
            return 1
        }
        let lists = model.todos.lists
        for (title, items) in [("To do", lists.open), ("Maybe", lists.maybe), ("Older", lists.older)] where !items.isEmpty || title == "To do" {
            print("\(title) (\(items.count))")
            for item in items { print("  " + [item.text, item.dayWords(), item.origin()].filter { !$0.isEmpty }.joined(separator: "  |  ")) }
        }
        return 0
    }
}
