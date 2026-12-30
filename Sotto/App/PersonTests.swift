import AppKit
import SwiftUI

/// Checks for the page of a person. Everyone in here is made up.
extension SelfTest {
    /// Meetings that have the hard cases: two people called Dana, a guess, a
    /// rename, someone only invited, and notes that list action items.
    @discardableResult
    static func addPeopleMeetings(_ store: Store) -> [String: String] {
        var ids: [String: String] = [:]
        func add(
            _ title: String, daysAgo: Double, names: [String: String], people: [String], calendar: Bool = false,
            lines: [(String, String)], notes: String = "", suggestions: [String: NameSuggestion]? = nil
        ) {
            let id = "person-" + title.lowercased().replacingOccurrences(of: " ", with: "-")
            ids[title] = id
            _ = try? store.beginMeeting(id: id, micFile: "none", systemFile: "none")
            store.updateMeeting(id) {
                $0.createdAt = Date().addingTimeInterval(-daysAgo * 86_400)
                $0.details.title = title
                $0.details.autoTitle = false
                $0.details.speakerNames = names
                $0.details.people = people
                $0.details.peopleFromCalendar = calendar ? true : nil
                $0.details.notes = notes.isEmpty ? nil : notes
                $0.details.suggestions = suggestions
                $0.status = .done
                $0.duration = 900
                $0.micFile = nil
                $0.systemFile = nil
            }
            for (index, line) in lines.enumerated() {
                store.addSegment(
                    MeetingSegment(
                        id: "\(id)-\(index)", meetingID: id, track: line.0 == "me" ? .mic : .system, speaker: line.0, start: Double(index) * 12,
                        end: Double(index) * 12 + 9, text: line.1))
            }
        }
        add(
            "Garden plan", daysAgo: 2, names: ["s1": "Dana Lopez", "s2": "Dana Smith"], people: ["Dana Lopez", "Dana Smith"],
            lines: [
                ("s1", "The greenhouse needs a new roof before the spring."), ("me", "What would that cost, Dana Lopez?"),
                ("s2", "About two thousand, I asked a builder."), ("s1", "I will call the builder on Monday."), ("me", "I will find the drawings."),
            ],
            notes: """
                ## Summary
                Dana Lopez wants a new greenhouse roof.

                ## Action items
                - Dana Lopez: call the builder on Monday
                - Dana Smith: send the offer for two thousand
                - Order the seeds
                """)
        add(
            "Budget round", daysAgo: 9, names: ["s1": "Dana Lopez"], people: ["Dana Lopez"],
            lines: [
                ("s1", "I would rather repair the roof than replace it."), ("me", "Then we compare both offers."),
                ("s1", "Fine, the comparison should be ready by the ninth."),
            ],
            notes: """
                ## Decisions
                - Compare repairing with replacing.

                ## Action items
                - Dana: compare the two roof offers by the 9th
                - Me: book the inspection
                """)
        add(
            "Open day", daysAgo: 16, names: ["s2": "Dana Smith"], people: ["Dana Smith"],
            lines: [
                ("s1", "The visitors liked the herb corner the most."), ("s2", "Dana Lopez planted it last year."), ("s1", "We should label the plants."),
            ], suggestions: ["s1": NameSuggestion(name: "Dana Lopez", reason: .voice)])
        add("Supplier visit", daysAgo: 23, names: ["s1": "Bram"], people: ["Bram", "Dana Lopez"], lines: [("s1", "The pots arrive in two boxes."), ("me", "Tell Dana, she ordered them.")])
        add("Yearly review", daysAgo: 30, names: [:], people: ["Dana Lopez", "Will"], calendar: true, lines: [("me", "Nobody is here yet, it will start late.")])
        store.saveTerms([
            VocabularyTerm(text: "Dana Lopez", kind: .person, note: "head gardener"), VocabularyTerm(text: "Bram", kind: .person),
            VocabularyTerm(text: "Ilse", kind: .person),
        ])
        return ids
    }

    private static func removePeopleMeetings(_ store: Store) {
        store.meetings.map(\.id).filter { $0.hasPrefix("person-") }.forEach(store.deleteMeeting)
        store.deleteTerms(Set(store.terms.map(\.id)))
    }

    static func personChecks(_ model: AppModel) async {
        let folder = Paths.root.appendingPathComponent("people", isDirectory: true)
        try? Paths.ensureDirectory(folder)
        let database = folder.appendingPathComponent("people.sqlite")
        guard let store = try? Store(vault: model.vault, url: database) else { return check("people store opens", false) }
        let ids = addPeopleMeetings(store)
        func page(_ name: String, own: String = "Robin") -> PersonPage {
            let book = PeopleBook(terms: store.terms, ownName: own)
            return store.index.pageNow(book.person(named: name) ?? PersonRef(id: "none", name: name), book)
        }
        func said(_ name: String, _ text: String = "") -> [String] {
            let book = PeopleBook(terms: store.terms, ownName: "Robin")
            return store.index.inspect { PersonPage.said(text, by: book.keys(of: book.person(named: name)!), in: $0).hits.map(\.line) }
        }

        let dana = page("Dana Lopez")
        check("a page lists every meeting, newest first", dana.visits.map(\.title) == ["Garden plan", "Budget round", "Open day", "Supplier visit", "Yearly review"], "\(dana.visits.map(\.title))")
        check("being heard, guessed, listed and invited are told apart",
            dana.visits.map(\.presence) == [.heard(2), .heard(2), .maybe(2, "Speaker 1"), .listed, .invited], "\(dana.visits.map(\.presence))")
        check("a meeting opens at their first line, or at the list of people",
            dana.visits[0].hit.line == "person-garden-plan-0" && dana.visits[3].hit.line == "people")
        check("their page has what they said, and a guess is marked",
            said("Dana Lopez").count == 6 && dana.saidCount == 6
                && store.index.searchNow("herb corner").hits.first?.guess == "Dana Lopez")
        check("what they said can be searched", said("Dana Lopez", "roof") == ["person-garden-plan-0", "person-budget-round-0"] && said("Dana Lopez", "builder two thousand").isEmpty)

        let smith = page("Dana Smith")
        check("two people with the same first name have their own pages",
            smith.visits.map(\.title) == ["Garden plan", "Open day"] && said("Dana Smith").count == 2 && dana.namesakes.map(\.name) == ["Dana Smith"] && smith.namesakes.map(\.name) == ["Dana Lopez"])
        check("what others said about them is kept apart",
            Set(dana.about.map(\.line)) == ["person-garden-plan-1", "note:1", "person-open-day-1", "note:3"] && !dana.about.contains { $0.speaker == "Dana Lopez" }, "\(dana.about.map(\.id))")
        check("a first name two people share is not taken for one of them", dana.leavesOut == "Dana" && !dana.about.contains { $0.text.contains("Tell Dana") })
        check("one person's first name is enough when it is only theirs", page("Bram").leavesOut == nil && page("Bram").namesakes.isEmpty)

        check("action items are theirs only when the notes or they say so",
            dana.tasks.map(\.text) == ["call the builder on Monday", "compare the two roof offers by the 9th"], "\(dana.tasks.map(\.text))")
        check("the other Dana has her own", smith.tasks.map(\.text) == ["send the offer for two thousand"])
        check("an action item opens at its line", dana.tasks.first?.hit?.field == .note && page("Me").tasks.first?.hit?.line == "person-garden-plan-4")
        check("a promise is not small talk",
            PersonPage.isPromise("I will send the offer") && !PersonPage.isPromise("I will be late today") && !PersonPage.isPromise("Do you think I will send it?") && !PersonPage.isPromise("I will not send the offer"))

        let mine = page("Me")
        check("the owner has a page", mine.person.isMe && mine.visits.count == 4 && page("Robin").person.isMe && mine.tasks.map(\.text) == ["I will find the drawings.", "book the inspection"], "\(mine.visits.count) \(mine.tasks.map(\.text))")
        let ilse = page("Ilse")
        check("someone with no meetings has an empty page", ilse.visits.isEmpty && ilse.tasks.isEmpty && ilse.about.isEmpty && ilse.saidCount == 0)
        check("a name that is also a word is found by its capital", page("Will").about.isEmpty && page("Will").visits.first?.presence == .invited)
        check("nobody has a page for a voice without a name", PeopleBook(terms: store.terms, ownName: "").person(named: "Speaker 2") == nil)

        // Done, and kept when the notes are written again.
        guard let garden = ids["Garden plan"], let call = dana.tasks.first, let promise = mine.tasks.first else { return check("tasks to tick", false) }
        store.setDone(true, call)
        check("an action item can be ticked off", page("Dana Lopez").open.count == 1 && page("Dana Lopez").done.map(\.text) == [call.text] && page("Dana Smith").open.count == 1)
        store.setDone(true, promise)
        let ticked = page("Me").done.map(\.text)
        if let done = page("Me").done.first { store.setDone(false, done) }
        check("and opened again", ticked == [promise.text] && page("Me").done.isEmpty && page("Dana Lopez").done.map(\.text) == [call.text])
        store.updateMeeting(garden) {
            $0.details.notes = "## Action items\n- Dana Lopez: call the builder again on Monday\n- Dana Lopez: call the builder on the 14th\n- Dana Smith: call the builder on Monday"
        }
        let rewritten = page("Dana Lopez")
        check("a tick survives notes that are written again",
            rewritten.done.map(\.text) == ["call the builder again on Monday"] && rewritten.open.contains { $0.text.contains("14th") } && page("Dana Smith").done.isEmpty,
            "\(rewritten.done.map(\.text)) \(rewritten.open.map(\.text))")
        store.updateMeeting(garden) { $0.details.notes = "## Summary\nNothing left." }
        check("also when the notes no longer have it", page("Dana Lopez").done.map(\.text) == ["I will call the builder on Monday."] && page("Dana Lopez").done.first?.hit != nil)
        store.meetingSegments[garden]?.removeAll { $0.id == "person-garden-plan-3" }
        check("and when nobody says it any more", page("Dana Lopez").done.map(\.text) == [call.text] && page("Dana Lopez").done.first?.hit?.line == "title")
        try? store.reload()
        let reopened = try? Store(vault: model.vault, url: database)
        check("a tick is saved", reopened?.meeting(garden)?.details.done?.map(\.text) == [call.text])
        let bytes = ["", "-wal"].compactMap { try? Data(contentsOf: URL(fileURLWithPath: database.path + $0)) }
        check("and sealed", !bytes.contains { $0.range(of: Data("call the builder".utf8)) != nil || $0.range(of: Data("Dana Lopez".utf8)) != nil })
        let old = Data(#"{"title":"Sync","autoTitle":false,"people":["Ana"],"speakerNames":{}}"#.utf8)
        check("meetings saved before ticks still load", (try? JSONDecoder().decode(Meeting.Details.self, from: old))?.done == nil)

        tickChecks(model)

        // Renamed in the Directory: the meetings still say the old name.
        var term = store.terms.first { $0.text == "Dana Lopez" }!
        term.rename(to: "Dana Reyes")
        store.saveTerms([term])
        let renamed = page("Dana Reyes")
        check("a renamed person keeps their meetings", renamed.visits.count == 5 && renamed.person.id == page("Dana Lopez").person.id && renamed.otherNames == ["Dana Lopez"] && said("Dana Reyes").count == 6)
        check("an old name is not a spelling to replace", term.aliases.isEmpty && VocabularyText.apply(store.terms, to: "ask Dana Lopez") == "ask Dana Lopez")
        store.updateMeeting(garden) { $0.details.heard = ["s1": HeardVoice(samples: [VoiceSample(print: VoiceTests.voice(2), seconds: 20, source: .call)])] }
        store.forgetVoices(of: [term.id])
        check("forgetting a renamed person's voice reaches the old name", store.meeting(garden)?.voiceKeys.isEmpty == true)
        check("and takes back the question that came from the voice", page("Dana Reyes").visits.count == 4 && !page("Dana Reyes").visits.contains { $0.title == "Open day" })
        store.deleteMeeting(garden)
        check("a deleted meeting leaves the page at once", page("Dana Reyes").visits.count == 3 && page("Dana Reyes").done.isEmpty)
        store.deleteAll()
        try? Paths.ensure()

        personSpeed()
    }

    /// A tick has to stay on its own task, whatever happens around it.
    private static func tickChecks(_ model: AppModel) {
        func task(_ text: String) -> DoneTask { DoneTask(text: text, who: "Dana", at: Date()) }
        check("a rewritten task is told from another one",
            task("call the builder on Monday").matches("call the builder again on Monday") && !task("send the offer to Bram").matches("send the offer to Marek")
                && !task("approve the roof offer").matches("reject the roof offer") && !task("approve the roof offer").matches("approve the roof plan")
                && !task("send the offer").matches("send the offer to Marek") && !task("order the paint").matches("order the paint remover") && !task("order 3 pots").matches("order 4 pots"))
        check("a promise is judged by its own sentence",
            ["I will send it. Does that work?", "I will pass the contract to Bram", "That is not ready so I will fix it", "She asked me so I will send it"].allSatisfy(PersonPage.isPromise) && ["I don't know if I will send it", "He said I will send the offer", "I don't think I will do the roof", "I will probably not make it", "I think I'll pass on this one"]
                .allSatisfy { !PersonPage.isPromise($0) })
        check("a name at the start of a sentence can be a word",
            !PersonPage.mentions("Will", in: "Will that cost more?") && !PersonPage.mentions("Will", in: "Yes. Will the pots arrive?") && PersonPage.mentions("Will", in: "I asked Will about it")
                && !PersonPage.mentions("Dana", in: "Ask Dana Smith", except: ["Dana Smith"]) && PersonPage.mentions("Dana", in: "Ask Dana", except: ["Dana Smith"]))

        let folder = Paths.root.appendingPathComponent("ticks", isDirectory: true)
        try? Paths.ensureDirectory(folder)
        guard let store = try? Store(vault: model.vault, url: folder.appendingPathComponent("ticks.sqlite")) else { return check("tick store opens", false) }
        func add(_ id: String, _ names: [String: String], _ people: [String], _ lines: [(String, String)], _ tasks: [String], guess: [String: String] = [:]) {
            _ = try? store.beginMeeting(id: id, micFile: "none", systemFile: "none")
            store.updateMeeting(id) {
                $0.details.speakerNames = names
                $0.details.people = people
                $0.details.notes = "## Action items\n" + tasks.map { "- " + $0 }.joined(separator: "\n")
                $0.details.suggestions = guess.mapValues { NameSuggestion(name: $0, reason: .voice) }
                $0.status = .done
            }
            for (index, line) in lines.enumerated() {
                store.addSegment(
                    MeetingSegment(id: "\(id)-\(index)", meetingID: id, track: .system, speaker: line.0, start: Double(index) * 9, end: Double(index) * 9 + 5, text: line.1))
            }
        }
        func page(_ name: String, own: String = "Robin") -> PersonPage {
            let book = PeopleBook(terms: store.terms, ownName: own)
            return store.index.pageNow(book.person(named: name)!, book)
        }
        store.saveTerms([VocabularyTerm(text: "Dana Lopez", aliases: ["Dana"], kind: .person)])

        add("two", ["s1": "Dana Lopez", "s2": "Marek"], [], [("s1", "I will send the offer to Pim"), ("s2", "Good")],
            ["Dana Lopez: send the offer to Bram", "Dana Lopez: send the offer to Marek", "Dana & Marek: plant the herbs"])
        store.setDone(true, page("Dana Lopez").tasks.first { $0.text.hasSuffix("to Marek") }!)
        check("a tick stays on the task it was given to",
            page("Dana Lopez").done.map(\.text) == ["send the offer to Marek"] && page("Dana Lopez").open.contains { $0.text.hasSuffix("to Bram") })
        check("a promise is not hidden by a similar note", page("Dana Lopez").open.contains { $0.text.hasSuffix("to Pim") })
        store.setDone(true, page("Marek").tasks.first { $0.text == "plant the herbs" }!)
        check("a shared task is done for both", page("Dana Lopez").done.contains { $0.text == "plant the herbs" } && page("Marek").done.contains { $0.text == "plant the herbs" })

        add("other", ["s1": "Dana Smith"], [], [("s1", "Hello there everyone")], ["Dana: order the slate tiles"])
        check("a first name means the one who was there",
            page("Dana Smith").tasks.map(\.text) == ["order the slate tiles"] && !page("Dana Lopez").tasks.contains { $0.text == "order the slate tiles" }
                && !page("Dana Smith", own: "Dana Reed").tasks.contains { $0.text == "order the slate tiles" })

        add("guess", [:], [], [("s1", "I will water the seedlings tomorrow")], [], guess: ["s1": "Oda"])
        store.setDone(true, page("Oda").tasks[0])
        check("a promise by a guessed voice can be ticked", page("Oda").done.count == 1 && page("Oda").done[0].isGuess)
        store.updateMeeting("guess") {
            $0.details.speakerNames = ["s1": "Oda"]
            $0.details.suggestions = nil
        }
        check("and stays ticked once the name is confirmed", page("Oda").done.count == 1 && !page("Oda").done[0].isGuess)

        add("wrong", ["s1": "Vera"], [], [("s1", "Morning all of you")], ["Vera: paint the fence"])
        store.setDone(true, page("Vera").tasks[0])
        store.updateMeeting("wrong") {
            $0.details.speakerNames = ["s1": "Joris"]
            $0.details.notes = "## Action items\n- Joris: paint the fence"
        }
        check("a tick moves along when the voice was somebody else", page("Joris").done.map(\.text) == ["paint the fence"] && page("Vera").tasks.isEmpty)
        store.updateMeeting("wrong") { $0.details.notes = nil }
        check("also when the notes are gone", page("Joris").done.map(\.text) == ["paint the fence"] && page("Vera").tasks.isEmpty)
        add("short", ["s1": "Dana Lopez", "s2": "Marek"], [], [("s1", "Hello to everyone here"), ("s2", "Hi there")], ["Dana: send the offer"])
        store.setDone(true, page("Dana Lopez").tasks.first { $0.meetingID == "short" }!)
        store.updateMeeting("short") { $0.details.speakerNames["s1"] = "Omar" }
        check("a tick holds while the notes still have the old name", page("Dana Lopez").tasks.filter { $0.meetingID == "short" }.allSatisfy { $0.done != nil })
        store.updateMeeting("short") { $0.details.notes = "## Action items\n- Omar: send the offer" }
        check("and moves once they are rewritten", page("Omar").done.map(\.text) == ["send the offer"] && !page("Dana Lopez").tasks.contains { $0.meetingID == "short" })

        add("twins", ["s1": "Fay", "s2": "Fay"], [], [("s1", "I will water the plants"), ("s2", "I will feed the cat tonight")], [])
        check("two voices with one name list a promise once", page("Fay").tasks.count == 2 && Set(page("Fay").tasks.map(\.id)).count == 2)

        add("unnamed", [:], [], [("s1", "I will send the parcel")], ["Speaker 1: send the parcel"], guess: ["s1": "Gus"])
        check("a guessed promise is not hidden by a note for nobody", page("Gus").tasks.map(\.text) == ["I will send the parcel"])

        add("cut", ["s1": "Hedda", "s2": "Ivo"], [], [("s1", "the budget is eleven thousand yes I will order the cabinets"), ("s2", "Good to hear that")], [])
        store.setDone(true, page("Hedda").tasks[0])
        var (left, right) = (store.segments(of: "cut")[0], store.segments(of: "cut")[0])
        left.text = "the budget is eleven thousand"
        right = MeetingSegment(id: "cut-new", meetingID: "cut", track: .system, speaker: "s2", start: 3, end: 5, text: "yes I will order the cabinets")
        store.splitSegments("cut", ["cut-0": [.init(segment: left, words: []), .init(segment: right, words: [])]])
        check("a tick goes with the promise when its line is cut", page("Hedda").tasks.isEmpty && page("Ivo").done.map(\.text) == [right.text])
        store.deleteAll()
        try? Paths.ensure()
        correctedTickChecks(model)
    }

    /// Merging, undoing and telling apart again, through the controller.
    private static func correctedTickChecks(_ model: AppModel) {
        let (store, meetings) = (model.store, model.meetings)
        let id = "person-merge"
        _ = try? store.beginMeeting(id: id, micFile: "none", systemFile: "none")
        for (index, line) in [("s1", "Morning to all of you"), ("s3", "The slate arrives today"), ("s2", "Fine by me then")].enumerated() {
            store.addSegment(MeetingSegment(id: "\(id)-\(index)", meetingID: id, track: .system, speaker: line.0, start: Double(index) * 9, end: Double(index) * 9 + 5, text: line.1))
        }
        store.updateMeeting(id) {
            $0.details.speakerNames = ["s1": "Dana Lopez", "s2": "Marek"]
            $0.details.notes = "## Action items\n- Dana Lopez: send the offer"
            $0.status = .done
        }
        func page(_ name: String) -> PersonPage {
            let book = PeopleBook(terms: store.terms, ownName: "Robin")
            return store.index.pageNow(book.person(named: name)!, book)
        }
        store.setDone(true, page("Dana Lopez").tasks[0])
        let voice = store.meeting(id)?.details.done?.first?.speaker
        meetings.mergeVoices(id, "s1", into: "s3")
        check("a tick follows a merged voice", voice == "s1" && page("Dana Lopez").done.count == 1 && store.meeting(id)?.details.done?.first?.speaker == "s3")
        meetings.undoCorrection(id)
        check("and comes back when that is undone", page("Dana Lopez").done.count == 1 && store.meeting(id)?.details.done?.first?.speaker == "s1")
        store.deleteMeeting(id)
        store.deleteTerms(Set(store.terms.map(\.id)))
    }

    /// About three years of meetings.
    private static func personSpeed() {
        let index = SearchIndex()
        var snapshot = SearchIndex.Snapshot()
        for item in SearchSample(lines: 60_000).items where item.source == .meeting {
            var meeting = Meeting(id: item.id, createdAt: item.date)
            meeting.details.title = item.title
            meeting.details.autoTitle = false
            meeting.details.speakerNames = item.speakers.filter { $0.key != "me" }
            meeting.details.notes = "## Action items\n" + item.speakers.values.map { "- \($0): send the \(item.title)" }.joined(separator: "\n")
            snapshot.meetings.append(meeting)
            snapshot.segments[item.id] = item.lines.filter { $0.field == .spoken }.map {
                MeetingSegment(id: $0.id, meetingID: item.id, track: .system, speaker: $0.speaker ?? "s1", start: $0.start, end: $0.start + 5, text: $0.text)
            }
        }
        index.update(snapshot)
        let book = PeopleBook(terms: [VocabularyTerm(text: "Dana", kind: .person)], ownName: "")
        _ = index.pageNow(book.person(named: "Chris")!, book)
        var page: PersonPage?
        // Processor time of this thread, which does all of the work: waiting for a busy Mac is
        // not in it. A slow core still is, so it looks again before it says no.
        func best(_ look: () -> Void) -> Double {
            var best = Double.infinity
            for turn in 0..<15 where turn < 5 || best >= 400 { best = min(best, SearchBench.processorMilliseconds(look)) }
            return best
        }
        let dana = best { page = index.pageNow(book.person(named: "Dana")!, book) }
        let mine = best { _ = index.pageNow(book.owner, book) }
        let lines = best { _ = index.inspect { PersonPage.said("", by: ["dana"], in: $0) } }
        check("a page opens at once with years of meetings", min(dana, mine, lines) > 0.5 && dana < 400 && mine < 400 && lines < 400,
            String(format: "%d meetings, %d with Dana: page %.0f ms, own page %.0f ms, first lines %.0f ms", snapshot.meetings.count, page?.visits.count ?? 0, dana, mine, lines))
    }

    /// Keeps the main thread busy, as a slow start does.
    private static func stall(_ microseconds: UInt32) { usleep(microseconds) }

    // MARK: Screenshots

    /// `--person-snapshot <folder>`: the page in light and dark.
    static func personSnapshots(_ model: AppModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = model.store
        // Not the name of whoever runs this.
        let ownName = model.settings.meetingName
        model.settings.meetingName = "Robin"
        defer { model.settings.meetingName = ownName }
        addPeopleMeetings(store)
        let navigation = DashboardWindow.shared.navigation
        func window(_ view: AnyView, dark: Bool) -> NSWindow {
            let look = NSAppearance(named: dark ? .darkAqua : .aqua)
            let window = stage(
                AnyView(view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light)), size: NSSize(width: 1080, height: 700))
            window.appearance = look
            window.contentView?.appearance = look
            return window
        }
        let book = PeopleBook(terms: store.terms, ownName: model.settings.meetingName)
        // A page that was never open before goes to its line too, without a push.
        let fresh = window(AnyView(DashboardWindow.shared.environment(PersonView(person: book.person(named: "Dana Lopez")!))), dark: false)
        func offsets() -> [CGFloat] {
            func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
            return fresh.contentView.map(all)?.map { $0.contentView.bounds.origin.y } ?? []
        }
        var trace: [String] = []
        // As on a slow Mac: nothing is laid out for a while.
        try? await Task.sleep(nanoseconds: 60_000_000)
        stall(600_000)
        for step in 1...8 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            trace.append("\(step * 250): \(offsets().map { Int($0) })")
        }
        check("a page opens at its line", offsets().contains { $0 > 100 }, trace.joined(separator: " "))
        fresh.orderOut(nil)

        for (name, person, part) in [
            ("person-said", "Dana Lopez", PersonView.Part.said), ("person-meetings", "Dana Lopez", .meetings), ("person-tasks", "Dana Lopez", .tasks),
            ("person-about", "Dana Lopez", .about), ("person-none", "Ilse", .meetings), ("person-you", "Me", .tasks),
        ] {
            for dark in [false, true] {
                let view = DashboardWindow.shared.environment(PersonView(person: book.person(named: person)!, part: part))
                let shown = window(AnyView(view), dark: dark)
                try? await Task.sleep(nanoseconds: 900_000_000)
                capture(shown, to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
                shown.orderOut(nil)
            }
        }

        // From a search result to the page and back, with the keyboard.
        navigation.searchText = "greenhouse"
        navigation.openSearch()
        let whole = window(AnyView(DashboardWindow.shared.makeRootView(tab: .search)), dark: false)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        func press(_ code: CGKeyCode) async {
            let event = key(code, .maskCommand)
            if !whole.performKeyEquivalent(with: event) { whole.sendEvent(event) }
            try? await Task.sleep(nanoseconds: 900_000_000)
        }
        let before = navigation.searchChoice.hit?.id
        if navigation.searchChoice.hit?.personName == nil, let hit = store.index.searchNow("greenhouse").hits.first(where: { $0.personName != nil }) {
            navigation.searchChoice.pick(hit)
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        await press(34)
        check("Command-I opens the page of whoever said it", navigation.pages.map(\.name) == ["Dana Lopez"], "\(navigation.pages.map(\.name)) from \(before ?? "nothing")")
        capture(whole, to: folder.appendingPathComponent("person-from-search-light.png"))
        await press(33)
        check("Command-[ goes back to the search as it was", navigation.pages.isEmpty && navigation.tab == .search && navigation.searchText == "greenhouse")
        capture(whole, to: folder.appendingPathComponent("person-back-light.png"))
        whole.orderOut(nil)
        navigation.searchText = ""

        let directory = window(AnyView(DashboardWindow.shared.makeRootView(tab: .dictionary)), dark: false)
        try? await Task.sleep(nanoseconds: 700_000_000)
        capture(directory, to: folder.appendingPathComponent("person-directory-light.png"))
        directory.orderOut(nil)
        removePeopleMeetings(store)
    }
}
