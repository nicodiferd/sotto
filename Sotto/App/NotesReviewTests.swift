import Foundation

/// What the third review found about notes and backups, with examples of its own.
@MainActor
enum NotesReviewTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        restore(model, check)
        largeModel(model, check)
        await triedOnce(model, check)
        promises(check)
        days(check)
        twice(check)
    }

    /// T37: nothing is replaced that could not be saved first.
    private static func restore(_ model: AppModel, _ check: SafetyTests.Check) {
        let (fm, settings, backups, store) = (FileManager.default, model.settings, model.backups, model.store)
        let path = settings.backupFolderPath
        let folder = Paths.root.appendingPathComponent("read-only-backups", isDirectory: true)
        settings.backupFolderPath = folder.path
        let id = "third-later"
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            settings.backupFolderPath = path
            store.delete(id)
            backups.refresh()
        }
        guard let snapshot = backups.backupNow() else { return check("a snapshot to restore", false, backups.lastError ?? "") }
        _ = try? store.beginRecording(id: id, targetApp: "Mail", audioFile: "none")
        store.update(id) { $0.rawText = "the ferry leaves at noon"; $0.status = .done }
        try? fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        var said = ""
        do { try backups.restore(snapshot) } catch { said = error.localizedDescription }
        check("a restore that cannot save the present first changes nothing", said.hasPrefix("Nothing was restored") && store.item(id)?.rawText == "the ferry leaves at noon", said)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        said = ""
        do { try backups.restore(snapshot) } catch { said = error.localizedDescription }
        check("with room it goes ahead", said.isEmpty && store.item(id) == nil && (try? fm.contentsOfDirectory(atPath: folder.path))?.contains { $0.hasPrefix(BackupService.restorePrefix) } == true, said)
    }

    /// T58: checked notes come with the large model or not at all.
    private static func largeModel(_ model: AppModel, _ check: SafetyTests.Check) {
        let settings = model.settings
        let (chosen, wasOn) = (settings[.notesModel], settings.isOn(.checkedNotes))
        defer {
            settings[.notesModel] = chosen
            settings.setOn(.checkedNotes, wasOn)
        }
        let (large, small) = (NotesModel.choices.first(where: \.isLarge)!.id, "mlx-community/gemma-4-e4b-it-4bit")
        for (here, before) in [([], ""), ([small], ""), ([small], small), ([small], large), ([], large)] as [([String], String)] {
            settings[.notesModel] = before
            settings.setOn(.checkedNotes, false)
            check("no checked notes without the large model (\(here.count) here, \(before.isEmpty ? "none" : before == large ? "large" : "small") chosen)",
                !settings.turn(.checkedNotes, on: true) { here.contains($0) } && !settings.isOn(.checkedNotes) && settings[.notesModel] == before, "")
        }
        for before in ["", small, large] {
            settings[.notesModel] = before
            settings.setOn(.checkedNotes, false)
            check("with it on this Mac one click is enough", settings.turn(.checkedNotes, on: true) { _ in true } && settings.isOn(.checkedNotes) && settings[.notesModel] == large, "")
        }
        settings.setOn(.checkedNotes, false)
        settings.chooseNotesModel(small) { _ in true }
        check("choosing the smaller one does not turn them on", !settings.isOn(.checkedNotes) && settings[.notesModel] == small, "")
        check("and turning them off always works", settings.turn(.checkedNotes, on: false) && !settings.isOn(.checkedNotes), "")
    }

    /// T83: notes that came to nothing are not written again at every launch.
    private static func triedOnce(_ model: AppModel, _ check: SafetyTests.Check) async {
        let (store, meetings) = (model.store, model.meetings)
        let ready = model.models.polish
        defer { model.models.polish = ready }
        let nothing = SottoError.message("Nothing in this meeting could be written down with certainty.")
        for (name, notes) in [("without notes", nil), ("with older notes", "## Summary\nAbout the ferry.")] as [(String, String?)] {
            let id = "third-\(name.count)"
            NotesTests.add(model, id, NotesTests.talk)
            defer { store.deleteMeeting(id) }
            // As the writing leaves it when it begins and then ends in nothing.
            store.updateMeeting(id) { $0.details.notes = notes; $0.details.notesStale = true }
            meetings.notesFailed(id, nothing)
            let said = meetings.notesProblem[id]
            // Said to be ready, with nothing loaded: a try would leave another message.
            model.models.polish = .ready
            await meetings.refreshStaleNotes()
            check("notes that came to nothing are tried once (\(name))", said != nil && meetings.notesProblem[id] == said, meetings.notesProblem[id] ?? "none")
            store.updateMeeting(id) { $0.details.notesStale = true }
            store.updateSide(id) { $0.triedInVain = nil }
            meetings.notesFailed(id, SottoError.modelNotReady)
            check("a model that was not there is no answer (\(name))", store.side(id).triedInVain == nil && store.meeting(id)?.details.notesStale == true, "")
        }
    }

    /// T79: the task's own verb has to be the one that was promised.
    private static func promises(_ check: SafetyTests.Check) {
        var last = ""
        func holds(_ row: String, _ lines: [(String, String)], people: [String] = ["Me", "Dana", "Marek"]) -> Bool {
            let one = NotesTests.request(lines, people: people)
            guard let item = NotesWriter.parse(row + " " + (1...lines.count).map { "[\($0)]" }.joined()) else { return false }
            switch NotesWriter.check(item, among: one.lines, one) {
            case .success: return true
            case .failure(let why):
                last = why.rawValue
                return false
            }
        }
        for people in [["Me", "Dana"], ["Me", "Dana", "Marek", "Ana"]] {
            for line in [
                // The review's.
                "I'll ask Marek to send the contract to the lawyers.", "I will see who can send the contract to the lawyers.",
                "Marek and Ana, we will send the contract to the lawyers, so Ana does it.", "I thought I will send the contract to the lawyers, but Marek does it.",
                "I need to understand why we send the contract to the lawyers.", "Let me tell you how they send the contract to the lawyers.",
                // New ones.
                "I will phone the office so that they send the contract to the lawyers.", "I'm going to wait until Ana has sent the contract to the lawyers.",
                "I'll write down which people send the contract to the lawyers.", "We need to talk about when to send the contract to the lawyers.",
                "She told me we will send the contract to the lawyers.", "They think I will send the contract to the lawyers.", "I will be surprised if they send the contract to the lawyers.",
            ] { check("no task of Dana's (\(people.count) people): \(line)", !holds("TASK Dana: send the contract to the lawyers", [("Dana", line)], people: people), "") }
        }
        for line in [
            "I'll send the contract to the lawyers when Marek is back.", "Marek, I will send the contract to the lawyers.", "I will read the contract and send it to the lawyers.", "I think I'm going to send the contract to the lawyers now.",
            "I'll quickly go and send the contract to the lawyers.", "Yeah so I'm gonna send the contract to the lawyers tomorrow.",
        ] { check("Dana's task: \(line)", holds("TASK Dana: send the contract to the lawyers", [("Dana", line)]), last) }
        check("the asking itself is a task", holds("TASK Dana: ask Marek to water the plants", [("Dana", "I'll ask Marek to water the plants.")]), "")
        check("but the watering is nobody's yet", !holds("TASK Marek: water the plants", [("Dana", "I'll ask Marek who should water the plants.")]) && !holds("TASK Dana: water the plants", [("Dana", "I'll ask Marek to water the plants.")]), "")
        check("asked in one line and promised in the next", holds("TASK Dana: water the plants on the roof", [("Me", "Somebody has to water the plants on the roof."), ("Dana", "I'll do that.")]), last)
        check("asking somebody else is no promise to do it", !holds("TASK Dana: water the plants on the roof", [("Me", "Somebody has to water the plants on the roof."), ("Dana", "I'll ask Marek.")]), "")
        check("asked by name", holds("TASK Marek: measure the wall for the shelf", [("Me", "Marek, can we measure the wall for the shelf before we buy it?"), ("Marek", "Sure.")]), last)
        check("given by name", holds("TASK Marek: water the plants on the roof", [("Me", "Marek has to water the plants on the roof.")]), "")
    }

    /// T76: the day of something else is not the day of the task.
    private static func days(_ check: SafetyTests.Check) {
        let day = NotesTests.day
        for text in [
            // The review's.
            "Find out why the server went down on Monday", "Answer the mail Ana sent on Monday", "Fix what broke on Tuesday", "Send Marek the numbers from Friday", "Follow up on Monday's outage",
            // New ones.
            "Pay the plumber who came on Monday", "Clean up what the storm left before Friday", "Look into the outage on Monday", "Return the chairs we borrowed on Tuesday",
            "Ask why nobody answered by Friday", "Send tomorrow's agenda to Bo", "Call the guest whose room flooded on Sunday", "Find the eight people by Friday the eleventh", "Read the minutes of Monday",
        ] {
            let plain = "## Action items\n- Dana: \(text)"
            let checked = NotesDates.dated(.init(kind: .task, who: "Dana", text: text, lines: []), NotesTests.request(NotesTests.talk))
            check("no date for: \(text)", checked == text && MeetingNotes.dated(plain, on: day) == plain, checked)
        }
        for (text, date) in [
            ("Pay the plumber by Friday", "Jan 9"), ("Leave on Monday", "Jan 12"), ("Ask Ana to return the chairs before Tuesday", "Jan 13"), ("Mail the signed lease by this Friday", "Jan 9"),
            ("Clean the hall and lock it by Sunday", "Jan 11"),
        ] {
            let row = "- Dana: \(text)"
            check("a date for: \(text)", MeetingNotes.dated("## Action items\n\(row)", on: day).hasSuffix("\(text) (\(date))"), MeetingNotes.dated("## Action items\n\(row)", on: day))
        }
        check("a time of day may follow", NotesDates.dated("Pay the plumber by Friday afternoon", on: day) == "Pay the plumber by Friday (Jan 9) afternoon", "")
        func decided(_ text: String) -> String { NotesDates.dated(.init(kind: .decided, text: text, lines: []), NotesTests.request(NotesTests.talk)) }
        check("decisions follow the same rule", decided("The pool closes on Sunday") == "The pool closes on Sunday (Jan 11)" && !decided("The pool that leaked on Sunday will close").contains("(") && !decided("The pool was closed on Sunday").contains("("), "")
    }

    /// The same decision twice, in other words, from the same lines.
    private static func twice(_ check: SafetyTests.Check) {
        func left(_ one: String, _ two: String, _ lines: [Int], _ others: [Int]) -> [String] {
            NotesWriter.merged([.init(kind: .decided, text: one, lines: lines), .init(kind: .decided, text: two, lines: others)]).map(\.text)
        }
        let guests = ("The guests are families and pensioners (ages 60-75)", "The guests of the hotel will be families and pensioners")
        check("a decision said twice from the same lines is there once, with what it says more", left(guests.0, guests.1, [4, 5], [5, 4]) == [guests.0] && left(guests.1, guests.0, [4, 5], [4, 5]) == [guests.0], "\(left(guests.0, guests.1, [4, 5], [5, 4]))")
        check("also when one rests on fewer of them", left(guests.0, guests.1, [4, 5, 9], [5]) == [guests.0] && left(guests.1, guests.0, [4, 5, 9], [5]) == [guests.0], "")
        check("from other lines both stay", left(guests.0, guests.1, [4, 5], [5, 9]).count == 2, "")
        let lamp = ("The lamp will only have a dimmer with no extra party colors", "The lamp will be used only with a dimmer")
        check("an addition with a no is no opposite", left(lamp.0, lamp.1, [7], [7]) == [lamp.0], "\(left(lamp.0, lamp.1, [7], [7]))")
        for (one, two) in [
            ("They rent the hall in Bergen", "They do not rent the hall in Bergen"), ("The lamp comes with a dimmer", "The lamp comes with no dimmer"), ("The ticket costs 12 euros", "The ticket costs 15 euros"),
            ("The hall is rented without the kitchen", "The hall is rented with the kitchen"),
        ] { check("not the same thing: \(one) / \(two)", left(one, two, [7], [7]).count == 2, "") }
    }
}
