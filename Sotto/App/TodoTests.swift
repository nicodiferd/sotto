import AppKit
import SwiftUI

/// `--selftest --only todo`: what the list of things to do must never do: make
/// something up, lose a task that was certain, or forget what the owner said.
/// Everyone in here is made up.
@MainActor
enum TodoTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        days(check)
        talk(check)
        once(check)
        order(check)
        backing(check)
        await following(model, check)
        await firstStart(model, check)
        await reviewed(model, check)
        await awake(model, check)
        if let path = SelfTest.argument(after: "--snapshot") { await pictures(model, URL(fileURLWithPath: path), check) }
    }

    /// The owner's page and somebody else's on the practice data: `--only todo --snapshot <dir>`.
    private static func pictures(_ model: AppModel, _ folder: URL, _ check: SafetyTests.Check) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let own = model.settings.meetingName
        model.settings.meetingName = Practice.ownName
        defer { model.settings.meetingName = own }
        let sizes: [(NSSize, Bool)] = [(NSSize(width: 780, height: 520), false), (NSSize(width: 940, height: 640), true), (NSSize(width: 1_500, height: 950), false)]
        func shot(_ name: String, _ size: NSSize, _ dark: Bool, _ view: some View) async {
            let window = SelfTest.stage(AnyView(view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light)), size: size, dark: dark)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            SelfTest.capture(window, to: folder.appendingPathComponent("todo-\(name)-\(Int(size.width))\(dark ? "-dark" : "").png"))
            window.orderOut(nil)
        }
        func page(_ person: PersonRef, _ opensAll: Bool = false) -> some View { DashboardWindow.shared.environment(PersonView(person: person, part: .tasks, opensAll: opensAll)) }
        await shot("none", sizes[0].0, false, page(PeopleBook(terms: [], ownName: Practice.ownName).owner))
        PracticeData.fill(model)
        let book = PeopleBook(terms: model.store.terms, ownName: Practice.ownName)
        await model.todos.sync()
        let lists = model.todos.lists
        check("the practice list has something of everything", lists.open.count > 7 && lists.open[0].isLate() && !lists.maybe.isEmpty && !lists.older.isEmpty && lists.open.contains(where: \.isAdded),
            "\(lists.open.map { $0.text.prefix(30) + " " + $0.dayWords() }) maybe \(lists.maybe.map(\.text)) older \(lists.older.count)")
        for (size, dark) in sizes {
            await shot("you", size, dark, page(book.owner))
            await shot("you-open", size, dark, page(book.owner, true))
        }
        if let glass = lists.maybe.first { model.todos.notTask(glass) }
        await shot("undo", sizes[0].0, false, page(book.owner, true))
        if let dana = book.person(named: "Dana Lopez") { await shot("person", sizes[0].0, false, page(dana)) }
        model.store.deleteAll()
        try? Paths.ensure()
    }

    private static let calendar = Calendar(identifier: .gregorian)
    private static func date(_ key: String, hour: Int = 10) -> Date { TodoDay.date(key)!.addingTimeInterval(Double(hour) * 3_600) }

    // MARK: Days

    private static func days(_ check: SafetyTests.Check) {
        // December 28, 2026 is a Monday.
        let monday = date("2026-12-28")
        let wanted: [(String, String?)] = [
            ("call the builder by Friday", "2027-01-01"), ("call the builder by Friday (Jan 1)", "2027-01-01"), ("send the offer tomorrow", "2026-12-29"), ("send the offer today", "2026-12-28"),
            ("compare the offers by the 9th", "2027-01-09"), ("send it before January 4", "2027-01-04"), ("send it by the 4th of January", "2027-01-04"), ("pay it on Dec 31st", "2026-12-31"),
            // Nothing below names one day it can mean.
            ("call the builder", nil), ("call the builder by Monday", nil), ("call the builder next Friday", nil), ("send it next week", nil), ("send it every Friday", nil),
            ("send it on Tuesday or Friday", nil), ("find the invoice from November 3", nil), ("paint the 4th floor", nil), ("order 12 pots", nil), ("ask Mark 5 things", nil), ("pay it by February 30", nil),
            // The day of something else.
            ("Check the invoice from January 3 with the bank", nil), ("Update the numbers since January 2 in the report", nil), ("Review the January 5 release plan", nil), ("Pay the invoice from January 5", nil),
            ("sign the contract of May 12", nil), ("send tomorrow's agenda to Bo", nil), ("read the numbers from today", nil), ("move the meeting to January 5", nil),
            ("send it on January 5 at noon", "2027-01-05"), ("pay the rent January 5", "2027-01-05"), ("send it by Tuesday, January 5", "2027-01-05"), ("send it tomorrow to Bram", "2026-12-29"),
        ]
        let typed: [(String, String?)] = [
            ("Call Dana on Friday", "2027-01-01"), ("Pay the invoice Friday", "2027-01-01"), ("Send the deck to Dana on Thursday", "2026-12-31"), ("Pick up the dry cleaning on Thursday", "2026-12-31"),
            ("Submit the report by Friday at noon", "2027-01-01"), ("Finish the deck this Friday", "2027-01-01"), ("Lunch with Dana on Friday", "2027-01-01"), ("Finish the deck by EOD Thursday", "2026-12-31"),
            ("Call mom Monday", "2026-12-28"), ("Friday call Ana", "2027-01-01"), ("Meet Dana 1/14", "2027-01-14"), ("Pay the invoice from January 5", nil), ("Send the Friday report", nil), ("Water the plants every Friday", nil),
            ("Call Dana next Friday", nil), ("Read the notes from Friday", nil), ("Move it from Monday to Friday", nil), ("Buy 1/2 pound of nails", nil), ("Pay the rent", nil),
        ]
        for (text, day) in typed {
            let read = TaskDay.typed(text, on: monday, isDayFirst: false)
            check("a typed day: \(text)", read == day, read ?? "none")
        }
        check("a typed 5/1 in Europe", TaskDay.typed("Meet Dana 5/1", on: monday, isDayFirst: true) == "2027-01-05", "")
        for (text, day) in wanted {
            let read = TaskDay.read(text, on: monday)
            check("a day: \(text)", read == day, read ?? "none")
        }
        let words = [("2026-12-23", "5 days late"), ("2026-12-27", "1 day late"), ("2026-12-28", "Today"), ("2026-12-29", "Tomorrow"), ("2026-12-31", "Thursday")]
        check("how a day is said", words.allSatisfy { TodoDay.words($0.0, now: monday) == $0.1 } && TodoDay.words("2027-01-14", now: monday).contains("2027"), words.map { TodoDay.words($0.0, now: monday) }.joined(separator: ", "))
    }

    // MARK: What was said

    private static func talk(_ check: SafetyTests.Check) {
        func mine(_ text: String) -> [TaskTalk.Found] { TaskTalk.find([.init(id: "a", isMine: true, text: text)]) }
        let tasks = [
            ("Perfect, then I will clear the bench on Friday.", "clear the bench on Friday"), ("Um I'll uh send the offer to Bram, that is easier.", "send the offer to Bram"),
            ("I am going to call the glass supplier tomorrow.", "call the glass supplier tomorrow"), ("Okay so I\u{2019}ll ask Marek about the van.", "ask Marek about the van"),
            ("I need to renew the insurance.", "renew the insurance"), ("I'll order 3.5 meters of cable because the old one broke.", "order 3.5 meters of cable"),
        ]
        for (said, task) in tasks {
            let found = mine(said)
            check("said: \(task)", found.map(\.text) == [task], "\(found.map(\.text))")
        }
        let talk = [
            "I'll just put that there.", "I'll show you the notes again.", "So I will first uh", "I'll have a Big Mac, please.", "I will start with the agenda.", "I'll go back to the last slide.", "I will be late today.",
            "If you agree I will send the offer to Bram.", "He said I will send the offer to Bram.", "I will not send the offer to Bram.", "Do you think I will send the offer?", "I'll send it to them.", "I'll share my screen.",
            "I don't know if I will send the offer to Bram.", "I will present the numbers now.", "I'll take the minutes in this meeting.", "I'll say something about the budget.", "Let me check the time right now.",
        ]
        for said in talk { check("no task: \(said)", mine(said).isEmpty, "\(mine(said).map(\.text))") }
        func asked(_ question: String, _ answer: String) -> [String] { TaskTalk.find([.init(id: "a", isMine: false, text: question), .init(id: "b", isMine: true, text: answer)]).map(\.text) }
        check("asked, with a yes", asked("Can you send the drawings to Priya?", "Sure, no problem.") == ["send the drawings to Priya"] || asked("Can you send the drawings to Priya?", "Sure, will do.") == ["send the drawings to Priya"], "")
        check("asked, with a no", asked("Can you send the drawings to Priya?", "No, Marek has them.").isEmpty && asked("Can you send the drawings to Priya?", "Yes but not this week.").isEmpty, "")
        // Every word shown was said, in this order. On everything the self test has people say.
        let all = tasks.map(\.0) + talk + NotesSample.calls.flatMap { $0.talk.lines.map(\.text) }
        let made = all.flatMap(mine).filter { !isPiece($0.text, of: $0.quote) }
        check("every word of a short task was said, in this order", made.isEmpty && !all.flatMap(mine).isEmpty, "\(made.map(\.text))")
    }

    /// Every word of it is in the quote, in this order.
    static func isPiece(_ text: String, of quote: String) -> Bool {
        var rest = quote.split(whereSeparator: \.isWhitespace)[...]
        return text.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            // The last one may have lost its comma.
            guard let at = rest.firstIndex(where: { $0 == word || $0.trimmingCharacters(in: .punctuationCharacters) == word.trimmingCharacters(in: .punctuationCharacters) }) else { return false }
            rest = rest[(at + 1)...]
            return true
        }
    }

    // MARK: One thing once

    private static func row(_ text: String, _ meeting: String? = "a", _ day: String? = nil, source: Todo.Source = .notes, lines: [String] = [], at: Date = Date(), maybe: Bool = false) -> Todo {
        Todo(id: UUID().uuidString, source: meeting == nil ? .added : source, text: text, meetingID: meeting, lines: lines, at: at, day: day, isMaybe: maybe)
    }

    private static func once(_ check: SafetyTests.Check) {
        let same: [(Todo, Todo)] = [
            (row("Send the offer to Bram"), row("send the offer to Bram", "b")), (row("call the builder"), row("call the builder again", "b")),
            (row("find the drawings of the roof", lines: ["1"]), row("find the roof drawings", source: .said, lines: ["1"], maybe: true)),
            (row("send the offer to Bram by Friday (Jan 1)", "a", "2027-01-01"), row("send the offer to Bram", source: .said)),
        ]
        for (one, two) in same { check("once: \(one.text) and \(two.text)", Todo.grouped([one, two]).count == 1, "") }
        let two: [(Todo, Todo)] = [
            (row("send the offer to Bram"), row("send the offer to Marek", "b")), (row("send it to Bo"), row("send it to Al", "b")), (row("order 3 pots"), row("order 4 pots", "b")),
            (row("send the report on Monday"), row("send the report on Tuesday", "b")), (row("send the report by Friday", "a", "2027-01-01"), row("send the report by Friday", "b", "2027-01-08")),
            (row("send the report by Friday", "a", "2027-01-01"), row("send the report", "b")), (row("install v2 of the app"), row("install v3 of the app", "b")), (row("approve the roof offer"), row("reject the roof offer", "b")),
            (row("order the paint"), row("order the paint remover", "b")), (row("call Dana Smith"), row("call Dana Lopez")),
        ]
        for (a, b) in [
            ("update the agenda for the workshop", "update the agent for the workshop"), ("send the form", "send the format"), ("review the contract", "review the contractor"), ("clear the cache", "clean the cache"),
            ("fix the port", "fix the portal"), ("pay the account", "pay the accountant"), ("check the status", "check the stats"), ("finish the present", "finish the presentation"), ("fix the login page", "fix the logic page"),
        ] { check("two: \(a) and \(b)", Todo.grouped([row(a), row(b, "b")]).count == 2, "") }
        check("once: a plural", Todo.grouped([row("send the offers to Bram"), row("send the offer to Bram", "b")]).count == 1, "")
        for (one, other) in two { check("two: \(one.text) and \(other.text)", Todo.grouped([one, other]).count == 2, "") }
        let item = TodoLists([row("call the builder", "a"), row("Call the builder", "b")], title: { "Meeting \($0)" }).open
        check("one item has both places", item.count == 1 && item[0].places.count == 2 && item[0].ids.count == 2, "\(item.map(\.places.count))")
        // A year of meetings, in words as people use them.
        let verbs = ["send", "order", "call", "paint", "review", "check", "write", "fix", "update", "ask"]
        let things = ["offer", "contract", "roof", "greenhouse", "invoice", "poster", "budget", "ferry", "garden", "market", "release", "door"], ends = ["for Bram", "for the team", "with Priya", "before the fair", "again", "for the harbor", "at the office", "from the list", "and the plan", "with the bank", "for the client", "in the shed", "on the wall"]
        let long = (0..<1_500).map { row("\(verbs[$0 % 10]) the \(things[$0 / 10 % 12]) \(ends[$0 / 120 % 13])", "m\($0)") }
        func time() -> Double {
            let started = ContinuousClock.now
            _ = TodoLists(long, title: { $0 })
            return (ContinuousClock.now - started) / .milliseconds(1)
        }
        let (first, again) = (time(), (0..<3).map { _ in time() }.min()!)
        // Debug is several times slower, and the Mac is busy.
        check("a year of meetings is sorted at once", again < 400, String(format: "first %.0f ms, then %.0f ms", first, again))
    }

    private static func order(_ check: SafetyTests.Check) {
        let now = date("2026-12-28")
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
        var later = row("put off", at: ago(40))
        later.later = "2026-12-30"
        var maybe = row("a maybe from before", at: ago(3), maybe: true)
        maybe.isOld = true
        let typed = row("renew the passport", nil, at: ago(31))
        var kept = row("a maybe that was added", at: ago(45), maybe: true)
        kept.isKept = true
        check("what was typed or kept never leaves by itself", TodoLists([typed, kept], now: now, title: { $0 }).open.count == 2, "")
        var put = maybe
        put.later = "2026-12-30"
        let (hidden, back) = (TodoLists([put], now: now, title: { $0 }), TodoLists([put], now: date("2026-12-30"), title: { $0 }))
        check("an older one that was put off is seen on its day", hidden.older.isEmpty && hidden.maybe.isEmpty && hidden.later.count == 1 && back.maybe.count == 1 && back.older.isEmpty && back.later.isEmpty, "")
        check("long late steps back, late does not", TodoLists([row("a", "a", "2026-11-20", at: ago(60)), row("b", "b", "2026-12-10", at: ago(60))], now: now, title: { $0 }).open.map(\.text) == ["B"], "")
        check("tomorrow is not said beside its date", TodoLists([row("send Bram the offer tomorrow", "a", "2026-12-28", at: ago(1))], now: now, title: { $0 }).open.first?.text == "Send Bram the offer", "")
        let rows = [
            row("newer without a day", at: ago(1)), row("older without a day", "b", at: ago(9)), row("due soon", "a", "2026-12-30", at: ago(2)), row("three days late", "a", "2026-12-25", at: ago(50)),
            row("five days late", "a", "2026-12-23", at: ago(8)), row("from long ago", at: ago(31)), row("maybe one", source: .said, at: ago(1), maybe: true), later, maybe,
        ]
        let lists = TodoLists(rows, now: now, title: { $0 })
        check("late ones first, then by day, then the newest", lists.open.map(\.text) == ["Five days late", "Three days late", "Due soon", "Newer without a day", "Older without a day"], "\(lists.open.map(\.text))")
        check("a maybe is never in the list", lists.maybe.map(\.text) == ["Maybe one"], "\(lists.maybe.map(\.text))")
        check("old ones without a day step back", lists.older.map(\.text) == ["From long ago", "A maybe from before"], "\(lists.older.map(\.text))")
        let then = TodoLists(rows, now: date("2026-12-30"), title: { $0 })
        check("what was put off comes back on its day", then.open.contains { $0.text == "Put off" } && !lists.open.contains { $0.text == "Put off" }, "\(then.open.map(\.text))")
        check("the words of a row are the note's own", TodoText.shown("call the builder by Friday (Jan 1).") == "Call the builder by Friday" && TodoText.shown("iPhone back to Priya") == "iPhone back to Priya", "")
    }

    // MARK: Held to the transcript

    private static func backing(_ check: SafetyTests.Check) {
        let talk = [
            ("me", "Morning. The roof offer came in."), ("s1", "Good. Robin, can you send the offer to Bram by Friday?"), ("me", "Yes, I will send it."), ("s2", "I will order the glass for the greenhouse."),
            ("s1", "Can you call the insurance, Robin?"), ("me", "No, I can't, Marek has the number."), ("me", "Somebody should paint the fence."), ("s1", "Could you share the plan?"), ("me", "Sure. There, I just dropped it in the chat."),
        ]
        var meeting = Meeting(id: "back", createdAt: date("2026-12-28"))
        meeting.details.speakerNames = ["s1": "Dana", "s2": "Marek"]
        let segments = talk.enumerated().map { MeetingSegment(id: "l\($0.offset)", meetingID: "back", track: $0.element.0 == "me" ? .mic : .system, speaker: $0.element.0, start: Double($0.offset) * 6, end: Double($0.offset) * 6 + 5, text: $0.element.1) }
        let request = MeetingNotes.request(meeting, segments, terms: [], me: "Robin")
        func holds(_ who: String, _ text: String) -> Bool { TodoFinder.backing(text, who, request) != nil }
        check("given by name, with a yes, is certain", holds("Robin", "send the offer to Bram by Friday (Jan 1)"), "")
        check("promised is certain", holds("Marek", "order the glass for the greenhouse"), "")
        check("refused is not", !holds("Robin", "call the insurance"), "")
        check("nobody's is not", !holds("Robin", "paint the fence"), "")
        check("somebody else's is not", !holds("Robin", "order the glass for the greenhouse"), "")
        check("done in the meeting is not", !holds("Robin", "share the plan"), "")
        check("a day nobody said makes it no certain one", !holds("Marek", "order the glass for the greenhouse by Wednesday"), "")
        check("nor does a number", !holds("Marek", "order 12 panes of glass for the greenhouse"), "")
    }

    // MARK: Following the meetings

    private static func open(_ model: AppModel, _ name: String) -> Store? {
        let folder = Paths.root.appendingPathComponent("todo", isDirectory: true)
        try? Paths.ensureDirectory(folder)
        return try? Store(vault: model.vault, url: folder.appendingPathComponent(name))
    }

    private static func add(_ store: Store, _ id: String, daysAgo: Double, _ lines: [(String, String)], _ tasks: [String], names: [String: String] = ["s1": "Dana", "s2": "Marek"]) {
        _ = try? store.beginMeeting(id: id, micFile: "none", systemFile: "none")
        for (index, line) in lines.enumerated() {
            store.addSegment(MeetingSegment(id: "\(id)-\(index)", meetingID: id, track: line.0 == "me" ? .mic : .system, speaker: line.0, start: Double(index) * 9, end: Double(index) * 9 + 5, text: line.1))
        }
        store.updateMeeting(id) {
            $0.createdAt = Date().addingTimeInterval(-daysAgo * 86_400)
            $0.details.title = id
            $0.details.autoTitle = false
            $0.details.speakerNames = names
            $0.details.notes = notes(tasks)
            $0.status = .done
        }
    }
    private static func notes(_ tasks: [String]) -> String { "## Summary\nWe met.\n\n## Action items\n" + tasks.map { "- " + $0 }.joined(separator: "\n") }

    private static func following(_ model: AppModel, _ check: SafetyTests.Check) async {
        let own = model.settings.meetingName
        model.settings.meetingName = "Robin"
        defer { model.settings.meetingName = own }
        guard let store = open(model, "list.sqlite") else { return check("a store for the list", false, "") }
        store.setTodoStart(Date().addingTimeInterval(-90 * 86_400))
        let list = TodoList(store: store, settings: model.settings)
        list.mayWrite = { true }
        func texts(_ items: [TodoItem]) -> [String] { items.map(\.text) }
        func item(_ text: String) -> TodoItem? { (list.open + list.maybe + list.older + list.done).first { $0.text == text } }

        add(store, "Roof", daysAgo: 3, [
            ("s1", "Robin, can you send the offer to Bram?"), ("me", "Yes, I will send the offer to Bram."), ("me", "I will find the old drawings."), ("s2", "I will order the glass for the greenhouse."), ("me", "And I'll clear the bench in the shed."),
        ], ["Robin: send the offer to Bram", "Robin: repaint the entire barn", "Marek: order the glass for the greenhouse", "Robin: order the glass for the greenhouse"])
        await list.sync()
        check("only what holds is in the list", texts(list.open) == ["Send the offer to Bram"], "\(texts(list.open))")
        check("the rest is a maybe", Set(texts(list.maybe)) == ["Repaint the entire barn", "Order the glass for the greenhouse", "Find the old drawings", "Clear the bench in the shed"], "\(texts(list.maybe))")
        check("a maybe says what was heard", item("Find the old drawings")?.quote == "I will find the old drawings.", item("Find the old drawings")?.quote ?? "")
        check("reading again changes nothing", await { let before = store.todos; await list.sync(); return store.todos == before }(), "")

        // The ways out, each with a way back.
        if let one = item("Repaint the entire barn") {
            list.notTask(one)
            let isGone = item("Repaint the entire barn") == nil && list.undo != nil
            list.takeBack()
            check("Not a Task, and Undo", isGone && item("Repaint the entire barn") == one && list.undo == nil, "")
            list.notTask(one)
        }
        if let one = item("Order the glass for the greenhouse") {
            list.notMine(one)
            for _ in 0..<100 where list.undo?.message != "Moved to Marek" { try? await Task.sleep(nanoseconds: 20_000_000) }
            let book = PeopleBook(terms: store.terms, ownName: "Robin")
            check("Not Mine goes to whoever it belongs to", list.undo?.message == "Moved to Marek" && texts(list.given(to: book.person(named: "Marek")!)) == ["Order the glass for the greenhouse"], list.undo?.message ?? "nothing")
        }
        if let one = item("Clear the bench in the shed") {
            list.keep(one)
            check("yes to a maybe puts it in the list", texts(list.open).contains("Clear the bench in the shed"), "")
        }
        list.add("  Call Ana\nabout the van ")
        check("one can be added", texts(list.open).contains("Call Ana about the van") && !list.add("  \n "), "\(texts(list.open))")
        if let one = item("Find the old drawings") {
            list.keep(one)
            if let kept = item("Find the old drawings") { list.putOff(kept, .tomorrow) }
            let isHidden = item("Find the old drawings") == nil
            list.now = { Date().addingTimeInterval(86_400) }
            await list.sync()
            check("Later hides it until its day", isHidden && texts(list.open).contains("Find the old drawings"), "")
            list.now = Date.init
            await list.sync()
        }

        // What was decided holds.
        func decided() -> Bool { item("Repaint the entire barn") == nil && item("Order the glass for the greenhouse") == nil && item("Find the old drawings") == nil && texts(list.open).contains("Clear the bench in the shed") }
        store.updateMeeting("Roof") { $0.details.notes = notes(["Robin: repaint the barn", "Robin: send the offer again to Bram", "Robin: order the glass for the greenhouse", "Marek: order the glass for the greenhouse"]) }
        await list.sync()
        check("notes that are written again bring nothing back", decided() && item("Repaint the barn") == nil, "\(texts(list.open)) \(texts(list.maybe))")
        check("and the task is still one", texts(list.open).filter { $0.hasPrefix("Send the offer") }.count == 1, "\(texts(list.open))")
        store.updateMeeting("Roof") { $0.details.speakerNames["s2"] = "Marek Novak" }
        await list.sync()
        check("nor does a new name", decided(), "\(texts(list.open))")
        store.updateMeeting("Roof") { $0.details.notes = "## Summary\nWe met." }
        await list.sync()
        let left = (list.maybe + list.older).first { $0.text.hasPrefix("Send the offer") }
        check("a task the notes lost leaves the open list, and says so", left?.origin() == "No longer in the notes of Roof", left?.origin() ?? "gone")
        if let left {
            list.setDone(true, left)
            await list.sync()
            check("and can be ticked off, where 4.0 reads it too", list.done.contains { $0.id == left.id } && store.meeting("Roof")?.details.done?.isEmpty == false, "\(store.meeting("Roof")?.details.done?.count ?? 0)")
            if let done = list.done.first(where: { $0.id == left.id }) { list.setDone(false, done) }
            await list.sync()
            check("and opened again", (list.maybe + list.older).contains { $0.id == left.id } && store.meeting("Roof")?.details.done == nil, "\(texts(list.open)) \(store.meeting("Roof")?.details.done?.map { "\($0.text) \($0.line ?? "-")" } ?? [])")
        }

        // A line that is cut where the speaker changes.
        let whole = store.segments(of: "Roof")[4]
        var (first, second) = (whole, whole)
        first.text = "And"
        second = MeetingSegment(id: "Roof-cut", meetingID: "Roof", track: .mic, speaker: "me", start: whole.start + 1, end: whole.end, text: "I'll clear the bench in the shed.")
        store.splitSegments("Roof", [whole.id: [.init(segment: first, words: []), .init(segment: second, words: [])]])
        await list.sync()
        check("a cut line keeps what was decided", decided() && texts(list.open + list.maybe).filter { $0 == "Clear the bench in the shed" }.count == 1, "\(texts(list.open)) \(texts(list.maybe))")

        // Somebody else's now.
        add(store, "Fence", daysAgo: 2, [("me", "I will paint the garden fence."), ("s1", "Good.")], ["Robin: paint the garden fence"])
        await list.sync()
        let wasMine = texts(list.open).contains("Paint the garden fence")
        store.relabelSegments("Fence", ["Fence-0": (speaker: "s1", echo: false)])
        store.updateMeeting("Fence") { $0.details.notes = notes(["Dana: paint the garden fence"]) }
        await list.sync()
        check("a task goes with its voice", wasMine && item("Paint the garden fence") == nil, "\(wasMine) \(texts(list.open))")

        // Twice.
        add(store, "Roof two", daysAgo: 1, [("me", "I will send the invoice to Priya."), ("s1", "Good.")], ["Robin: send the invoice to Priya"])
        add(store, "Roof three", daysAgo: 0.5, [("me", "I will send the invoice to Priya."), ("s1", "Good.")], ["Robin: send the invoice to Priya"])
        await list.sync()
        if let both = item("Send the invoice to Priya") {
            check("the same task in two meetings is one, with both places", both.places.map(\.title) == ["Roof three", "Roof two"] && texts(list.open + list.maybe).filter { $0 == both.text }.count == 1, "\(both.places.map(\.title))")
            list.setDone(true, both)
            await list.sync()
            check("and is done in both", item("Send the invoice to Priya")?.isDone == true && ["Roof two", "Roof three"].allSatisfy { store.meeting($0)?.details.done?.isEmpty == false }, "")
            if let done = item("Send the invoice to Priya") { list.setDone(false, done) }
            await list.sync()
        } else { check("the same task in two meetings is one, with both places", false, "\(texts(list.open))") }

        // What 4.0 does in between: a tick, and one taken back.
        let task = PersonPage.Task(id: "x", text: "send the invoice to Priya", who: "Robin", origin: .notes, date: Date(), title: "", meetingID: "Roof two", hit: nil)
        store.setDone(true, task)
        await list.sync()
        check("a tick from 4.0 counts for its own meeting", item("Send the invoice to Priya")?.places.map(\.title) == ["Roof three"] && list.done.contains { $0.places.map(\.title) == ["Roof two"] }, "\(list.done.map { $0.places.map(\.title) })")

        // Kept, sealed, in a backup, found, and gone with everything else.
        try? store.reload()
        let bytes = ["", "-wal"].compactMap { try? Data(contentsOf: URL(fileURLWithPath: store.databasePath + $0)) }
        check("it is sealed", !bytes.contains { $0.range(of: Data("about the van".utf8)) != nil || $0.range(of: Data("old drawings".utf8)) != nil }, "")
        check("one that was typed is found by search", store.index.searchNow("van").hits.contains { $0.source == .todo }, "\(store.index.searchNow("van").hits.count)")
        let backup = Paths.root.appendingPathComponent("todo/backup.sqlite")
        try? store.snapshot(to: backup)
        let count = store.todos.count
        store.deleteMeeting("Roof three")
        check("a row goes with its meeting", !store.todos.contains { $0.meetingID == "Roof three" } && store.todos.count < count
            && ((try? store.db.scalarInt("SELECT COUNT(*) FROM todo WHERE meeting_id = 'Roof three'")) ?? 1) == 0, "")
        try? store.restore(from: backup)
        check("a restored backup has the whole list", store.todos.count == count, "\(store.todos.count) of \(count)")
        try? store.db.exec("CREATE TRIGGER no_todo BEFORE INSERT ON todo BEGIN SELECT RAISE(ABORT, 'full'); END;")
        check("what could not be saved is not shown as saved", !list.add("Buy a ladder") && item("Buy a ladder") == nil, "")
        try? store.db.exec("DROP TRIGGER no_todo;")
        store.deleteAll()
        check("Delete Everything takes it along", store.todos.isEmpty && store.todoStart == nil && ((try? store.db.scalarInt("SELECT COUNT(*) FROM todo")) ?? 1) == 0, "")
        try? Paths.ensure()
    }

    /// `--selftest --old-version todo-write|todo-check <folder>`, with 4.0's own code in between.
    static func oldVersion(_ store: Store, _ model: AppModel, _ step: String, _ check: SafetyTests.Check) async {
        let own = model.settings.meetingName
        model.settings.meetingName = "Robin"
        defer { model.settings.meetingName = own }
        let list = TodoList(store: store, settings: model.settings)
        list.mayWrite = { true }
        func texts(_ items: [TodoItem]) -> [String] { items.map(\.text) }
        if step == "todo-write" {
            store.setTodoStart(Date().addingTimeInterval(-90 * 86_400))
            func hold(_ id: String, _ task: String) { add(store, id, daysAgo: 2, [("me", "I will \(task)."), ("s1", "Good.")], ["Robin: \(task)"]) }
            hold("ticked", "send the offer to Bram")
            hold("rewritten", "order the glass for the greenhouse")
            hold("lost", "paint the garden fence")
            hold("not-mine", "clean the big shed")
            hold("deleted", "call the insurance company")
            await list.sync()
            list.add("Call Ana about the van")
            for text in ["Order the glass for the greenhouse", "Clean the big shed"] { list.open.first { $0.text == text }.map(list.notTask) }
            return check("written", store.todos.count == 11 && list.open.count == 4, "\(store.todos.count) \(texts(list.open))")
        }
        await list.sync()
        check("4.0's tick is here", texts(list.done) == ["Send the offer to Bram"], "\(texts(list.done))")
        check("what 4.0 rewrote does not come back", !texts(list.open + list.maybe + list.older).contains { $0.contains("glass") || $0.contains("shed") }, "\(texts(list.open + list.maybe))")
        check("what was typed is still in the list, and what 4.0 lost is a maybe", texts(list.open) == ["Call Ana about the van"] && texts(list.maybe + list.older).contains("Paint the garden fence"), "\(texts(list.open))")
        check("what 4.0 deleted is gone", !store.todos.contains { $0.meetingID == "deleted" }, "")
    }

    /// What a review found: each of these failed once.
    private static func reviewed(_ model: AppModel, _ check: SafetyTests.Check) async {
        let own = model.settings.meetingName
        model.settings.meetingName = "Robin"
        defer { model.settings.meetingName = own }
        func texts(_ items: [TodoItem]) -> [String] { items.map(\.text) }
        func list(_ store: Store) -> TodoList {
            let list = TodoList(store: store, settings: model.settings)
            list.mayWrite = { true }
            return list
        }
        let weekday = Date().addingTimeInterval(2 * 86_400).formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "en_US")))

        // The first start on what 4.0 left.
        guard let before = open(model, "before.sqlite") else { return check("a store from before", false, "") }
        add(before, "Yesterday", daysAgo: 1, [("s1", "The offer to Bram is due by \(weekday)."), ("me", "I will call the glass supplier."), ("me", "I'll clean the big shed.")],
            ["Robin: send the offer to Bram by \(weekday)", "Robin: call the glass supplier", "Robin: think about a new boat"])
        add(before, "Long ago", daysAgo: 50, [("me", "I will paint the old gate.")], ["Robin: paint the old gate"])
        add(before, "Weeks ago", daysAgo: 20, [("me", "Good morning to all of you.")], ["Robin: sort the paint cans"])
        add(before, "Today", daysAgo: 0.1, [("me", "Good morning to all of you.")], ["Robin: ask around for a ladder"])
        let first = list(before)
        await first.sync()
        check("the first start keeps what is certain or has a day on Home", Set(texts(first.open)) == ["Call the glass supplier", "Send the offer to Bram by \(weekday)"], "\(texts(first.open))")
        check("what is not certain and from the last two weeks is asked about", Set(texts(first.maybe)) == ["Clean the big shed", "Think about a new boat", "Ask around for a ladder"], "\(texts(first.maybe)) \(texts(first.older))")
        check("and only what is from before starts under Older", Set(texts(first.older)) == ["Paint the old gate", "Sort the paint cans"], "\(texts(first.maybe)) \(texts(first.older))")
        // One of them becomes certain: the owner corrects its line.
        before.updateSide("Yesterday") {
            $0.lines = [NoteLine(id: "1", section: MeetingKind.tasks, text: "Robin: call the glass supplier", state: .edited), NoteLine(id: "2", section: MeetingKind.tasks, text: "Robin: think about a new boat", state: .edited)]
        }
        before.updateSide("Weeks ago") { $0.lines = [NoteLine(id: "3", section: MeetingKind.tasks, text: "Robin: sort the paint cans", state: .edited)] }
        await first.sync()
        check("one that became certain leaves Older and Maybe", Set(texts(first.open)).isSuperset(of: ["Think about a new boat", "Sort the paint cans"]), "\(texts(first.open)) \(texts(first.older))")

        // Ticked, in other words than it was said, and Sotto starts again.
        guard let store = open(model, "ticks.sqlite") else { return }
        store.setTodoStart(Date().addingTimeInterval(-90 * 86_400))
        add(store, "Bram", daysAgo: 1, [("me", "I will send the new offer to Bram and the glass people."), ("s1", "Good."), ("me", "I will order paint for the garden fence.")],
            ["Robin: Send Bram the new offer", "Robin: Order paint for the garden fence"])
        let one = list(store)
        await one.sync()
        check("said and noted in other words is one", one.open.count == 2 && one.maybe.isEmpty, "\(texts(one.open)) \(texts(one.maybe))")
        one.open.forEach { one.setDone(true, $0) }
        await one.sync()
        try? store.reload()
        let two = list(store)
        await two.sync()
        await two.sync()
        check("what was ticked does not come back at the next start", two.done.count == 2 && two.open.isEmpty && two.maybe.isEmpty, "\(texts(two.open)) \(texts(two.maybe)) \(texts(two.done))")
        store.updateMeeting("Bram") { $0.details.notes = notes(["Robin: send the new offer to Bram and the glass people", "Robin: Order fence paint"]) }
        await two.sync()
        await two.sync()
        check("nor when the notes are written again in other words", two.open.isEmpty && two.maybe.isEmpty, "\(texts(two.open)) \(texts(two.maybe))")
        store.updateMeeting("Bram") { $0.details.notes = notes(["Robin: send the new offer to Bram and the glass people", "Robin: Order fence paint", "Robin: order nails for the garden fence"]) }
        await two.sync()
        check("another task from the notes is still open", texts(two.open + two.maybe) == ["Order nails for the garden fence"], "\(texts(two.open + two.maybe)) done \(texts(two.done)) rows \(store.todos.filter { $0.meetingID == "Bram" }.map { "\($0.source) \($0.text) done \($0.isDone) \($0.answer?.rawValue ?? "") lines \($0.lines)" }) ticks \(store.meeting("Bram")?.details.done?.map(\.text) ?? [])")

        store.updateMeeting("Bram") { $0.details.notes = notes(["Robin: send the new offer to Bram and the glass people", "Robin: order nails for the garden fence", "Robin: order screws for the garden fence"]) }
        await two.sync()
        check("nor is another task done because one like it was", Set(texts(two.open + two.maybe)).isSuperset(of: ["Order nails for the garden fence", "Order screws for the garden fence"]), "\(texts(two.open + two.maybe))")

        // Answered or done before the notes are there.
        add(store, "Early", daysAgo: 0.5, [("me", "I will repair the lock on the shed."), ("me", "I will wash the blue van.")], [])
        await two.sync()
        two.maybe.first { $0.text.contains("lock") }.map { two.setDone(true, $0) }
        two.maybe.first { $0.text.contains("van") }.map(two.notTask)
        store.updateMeeting("Early") { $0.details.notes = notes(["Robin: repair the shed lock", "Robin: wash the van"]) }
        await two.sync()
        await two.sync()
        check("what was answered before the notes came holds", !texts(two.open + two.maybe).contains { $0.contains("lock") || $0.contains("van") }, "\(texts(two.open + two.maybe))")

        // Given away, and back.
        add(store, "Glass", daysAgo: 0.4, [("s2", "I will order the glass for the greenhouse.")], ["Robin: order the glass for the greenhouse"])
        await two.sync()
        let marek = PeopleBook(terms: store.terms, ownName: "Robin").person(named: "Marek")!
        if let glass = two.maybe.first(where: { $0.text.contains("glass") }) {
            two.notMine(glass)
            for _ in 0..<100 where two.given(to: marek).isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }
            two.given(to: marek).first.map { two.setDone(true, $0) }
            await two.sync()
            let isTicked = two.given(to: marek).first?.isDone == true
            two.given(to: marek).first.map { two.setDone(false, $0) }
            two.given(to: marek).first.map(two.isMine)
            check("one given to somebody can be ticked and taken back", isTicked && two.given(to: marek).isEmpty && texts(two.open).contains("Order the glass for the greenhouse"), "\(isTicked) \(texts(two.open))")
        } else { check("one given to somebody can be ticked and taken back", false, "\(texts(two.maybe))") }

        // The question before a meeting is deleted.
        if let glass = two.open.first(where: { $0.text.contains("glass") }) { two.putOff(glass, .nextWeek) }
        check("deleting a meeting counts what leaves the list, also what is put off", store.openTodos(of: "Glass") == 1 && store.openTodos(of: "Early") == 0, "\(store.openTodos(of: "Glass")) \(store.openTodos(of: "Early"))")
        [before, store].forEach { $0.deleteAll() }
        try? Paths.ensure()
    }

    /// A call that is being recorded wakes nobody.
    private static func awake(_ model: AppModel, _ check: SafetyTests.Check) async {
        guard let store = open(model, "awake.sqlite") else { return }
        add(store, "Over", daysAgo: 1, [("me", "I will send the offer to Bram.")], ["Me: send the offer to Bram"])
        let list = TodoList(store: store, settings: model.settings)
        list.mayWrite = { true }
        list.start()
        for _ in 0..<200 where !list.isReady { try? await Task.sleep(nanoseconds: 25_000_000) }
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        let reads = list.reads
        _ = try? store.beginMeeting(id: "live", micFile: "none", systemFile: "none")
        for line in 0..<30 {
            store.addSegment(MeetingSegment(id: "live-\(line)", meetingID: "live", track: .mic, speaker: "me", start: Double(line), end: Double(line) + 0.9, text: "I will count to \(line) in the greenhouse."))
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        check("new lines of a running call do not wake the list", list.reads == reads, "\(list.reads - reads) more")
        store.updateMeeting("live") { $0.status = .done; $0.details.notes = notes(["Me: water the seedlings"]) }
        for _ in 0..<200 where list.maybe.isEmpty && list.older.isEmpty { try? await Task.sleep(nanoseconds: 25_000_000) }
        check("the end of the call does", list.reads > reads && (list.maybe + list.older).contains { $0.text == "Water the seedlings" }, "\(list.maybe.map(\.text))")
        store.deleteAll()
        try? Paths.ensure()
    }

    private static func firstStart(_ model: AppModel, _ check: SafetyTests.Check) async {
        let own = model.settings.meetingName
        model.settings.meetingName = "Robin"
        defer { model.settings.meetingName = own }
        guard let store = open(model, "first.sqlite") else { return check("a store from before", false, "") }
        for day in 1...6 {
            add(store, "Week \(day)", daysAgo: Double(day), [("me", "I will send the offer number \(day) to Bram."), ("me", "I'll clean the shed number \(day) tomorrow.")], ["Robin: send the offer number \(day) to Bram", "Robin: buy paint number \(day)"])
        }
        func texts(_ items: [TodoItem]) -> [String] { items.map(\.text) }
        add(store, "Autumn", daysAgo: 20, [("me", "I'll clean the shed number 9 tomorrow.")], ["Robin: buy paint number 9"])
        let list = TodoList(store: store, settings: model.settings)
        list.mayWrite = { false }
        await list.sync()
        check("a command that only looks writes nothing", list.open.count == 6 && store.todos.isEmpty && store.todoStart == nil, "\(list.open.count) \(store.todos.count)")
        list.mayWrite = { true }
        await list.sync()
        check("the first start shows what is certain, asks about two weeks and folds the rest", list.open.count == 6 && list.maybe.count == 12 && list.older.count == 2, "\(list.open.count) \(list.maybe.count) \(list.older.count)")
        let before = list.older
        list.clearOlder()
        let isEmpty = list.older.isEmpty && list.undo != nil && list.open.count == 6
        list.takeBack()
        check("Clear Older, and Undo", isEmpty && list.older == before, "")
        list.clearOlder()
        add(store, "New", daysAgo: -0.01, [("me", "I'll water the seedlings in the greenhouse.")], [])
        await list.sync()
        check("later maybes are asked about", list.maybe.count == 13 && list.maybe.contains { $0.text == "Water the seedlings in the greenhouse" } && list.older.isEmpty, "\(list.maybe.map(\.text)) \(list.older.count)")
        // Another start.
        let again = TodoList(store: store, settings: model.settings)
        again.mayWrite = { true }
        try? store.reload()
        await again.sync()
        check("the next start shows the same", [again.open, again.maybe, again.older, again.done].map { $0.map(\.ids) } == [list.open, list.maybe, list.older, list.done].map { $0.map(\.ids) }, zip(again.open + again.maybe, list.open + list.maybe).first { $0 != $1 }.map { "\($0) \($1)" } ?? "")
        model.settings.setOn(.todoList, false)
        let off = TodoList(store: store, settings: model.settings)
        await off.sync()
        check("switched off, nothing is read or written", !off.isReady && off.lists == TodoLists(), "")
        model.settings.setOn(.todoList, true)
        store.deleteAll()
        try? Paths.ensure()
    }
}
