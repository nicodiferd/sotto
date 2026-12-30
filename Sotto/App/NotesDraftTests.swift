import AppKit
import SwiftUI

/// Better notes without a trip to Settings: the line that offers them, drafts
/// that are written again, one truth for tasks, and nothing cut off in silence.
@MainActor
enum NotesDraftTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        await cutOff(check)
        picker(model, check)
        await drafts(model, check)
        await tasks(model, check)
        await shared(model, check)
        await reviewed(model, check)
        await nobodyThere(model, check)
    }

    // MARK: Nothing cut off in silence

    private static func turns(_ count: Int, words: Int = 40) -> [MeetingNotes.Turn] {
        (0..<count).map { .init(text: "Dana: turn\($0) " + Array(repeating: "word", count: words - 2).joined(separator: " "), start: Double($0) * 60, end: Double($0) * 60 + 50) }
    }

    private static func cutOff(_ check: SafetyTests.Check) async {
        struct Slow: Error {}
        let merged = "## Summary\nAll of it."
        // Three parts; whatever holds turn 100 loops until its limit.
        var asked: [String] = []
        let long = turns(150)
        let found = try? await MeetingNotes.write(long, people: []) { instructions, prompt, _, _ in
            guard instructions == MeetingNotes.partInstructions else { asked.append(prompt); return .init(text: merged) }
            let isStuck = prompt.contains("turn100 ") && prompt.contains("turn70 ")
            return isStuck ? .init(text: "- Topic: the same\n- Topic: the same\n- Topic: the sa", isCutOff: true) : .init(text: prompt.contains("turn100 ") ? "- Task: Dana: paint the fence" : "- Topic: \(prompt.count)")
        }
        check("a part whose reply was cut off is split and read again", found?.missing.isEmpty == true && asked.first?.contains("paint the fence") == true && asked.first?.contains("the same") == false, "\(found?.missing ?? [])")

        // Always stuck: what is missing is named, and small.
        let stuck = try? await MeetingNotes.write(long, people: []) { instructions, prompt, _, _ in
            guard instructions == MeetingNotes.partInstructions else { asked.append(prompt); return .init(text: merged) }
            return prompt.contains("turn100 ") ? .init(text: "- Topic: whole line\n- Topic: whole line\n- Topic: ha", isCutOff: true) : .init(text: "- Topic: fine")
        }
        let spot = stuck?.missing.first
        check("what is still missing is named with its times", stuck?.missing.count == 1 && spot!.start <= 6_000 && spot!.end >= 6_050 && spot!.end - spot!.start < 600 && stuck?.text == merged, "\(stuck?.missing ?? [])")
        check("and its whole lines still count, once", asked.last?.components(separatedBy: "whole line").count == 2 && asked.last?.contains("Topic: ha\n") == false, "")

        let late = try? await MeetingNotes.write(long, people: []) { instructions, prompt, _, _ in
            guard instructions == MeetingNotes.partInstructions else { return .init(text: merged) }
            if prompt.contains("turn0 ") { throw Slow() }
            return .init(text: "- Topic: fine")
        }
        check("one part that times out does not cost the meeting its notes", late?.text == merged && late?.missing.first?.start == 0 && late?.missing.count == 1, "\(late?.missing ?? [])")
        var isPassedOn = false
        do { _ = try await MeetingNotes.write(long, people: []) { _, _, _, _ in throw SottoError.modelNotReady } } catch SottoError.modelNotReady { isPassedOn = true } catch {}
        check("without a model there are no notes, and no hole in them", isPassedOn, "")

        // A short meeting, and the last step.
        var steps: [String] = []
        let short = try? await MeetingNotes.write(turns(20), people: []) { instructions, _, limit, _ in
            steps.append("\(instructions == MeetingNotes.instructions ? "whole" : instructions == MeetingNotes.partInstructions ? "part" : "merge") \(limit)")
            if instructions == MeetingNotes.instructions { return .init(text: "## Summary\nHalf", isCutOff: true) }
            if instructions == MeetingNotes.partInstructions { return .init(text: "- Decision: the blue boat\n- Task: Marek: call the harbor\n- Question: when is high tide") }
            return .init(text: "## Summary\nThe boat trip.\n\n## Decisions\n- The blue boat\n\n## Action items\n- Mar", isCutOff: true)
        }
        check("a short meeting is read again in two halves", steps == ["whole 700", "part 500", "part 500", "merge 800", "merge 1600"], "\(steps)")
        let padded = "## Summary\nThey talked about the boat. Key decisions included a band and a mayor. The meeting concluded with a celebration.\n\n## Decisions\n- The meeting ended early"
        check("a summary neither lists decisions nor makes up an ending", MeetingNotes.withoutEmptySummary(padded) == "## Summary\nThey talked about the boat.\n\n## Decisions\n- The meeting ended early", MeetingNotes.withoutEmptySummary(padded))
        check("but one is better than none", MeetingNotes.withoutEmptySummary("## Summary\nThe meeting ended with a plan.") == "## Summary\nThe meeting ended with a plan.", "")
        check("and what the last step had no room for comes from the parts", short?.text == "## Summary\nThe boat trip.\n\n## Decisions\n- The blue boat\n\n## Action items\n- Marek: call the harbor\n\n## Open questions\n- when is high tide", short?.text ?? "nothing")
    }

    // MARK: The picker

    private static func picker(_ model: AppModel, _ check: SafetyTests.Check) {
        let settings = model.settings
        defer { restore(model) }
        let large = NotesModel.choices[0].id
        check("every model on offer writes notes", NotesModel.choices.allSatisfy(\.isLarge), "\(NotesModel.choices.map(\.title))")
        settings.chooseNotesModel(large) { _ in true }
        let wasOn = settings.isOn(.checkedNotes) && settings.largeNotesModel { _ in true } != nil
        settings.chooseNotesModel("") { _ in true }
        check("back to the cleanup model switches checked notes off again", wasOn && !settings.isOn(.checkedNotes) && settings.largeNotesModel { _ in true } == nil, "")
        // What 4.1 can leave behind.
        settings[.notesModel] = "mlx-community/gemma-4-e4b-it-4bit"
        settings.setOn(.checkedNotes, true)
        settings.mendNotesModel()
        check("a choice that never wrote is taken back", settings[.notesModel].isEmpty && !settings.isOn(.checkedNotes), "")
        settings.chooseNotesModel(large) { _ in true }
        settings.mendNotesModel()
        check("the large one stays chosen", settings[.notesModel] == large && settings.isOn(.checkedNotes), "")
    }

    private static func restore(_ model: AppModel) {
        model.settings.reset(.notesModel)
        model.settings.reset(.notesOffer)
        model.settings.setOn(.checkedNotes, false)
    }

    // MARK: Drafts

    /// Whether there is room, for the stand-in.
    private final class Room: @unchecked Sendable {
        private let lock = NSLock()
        private var has = false
        var isThere: Bool {
            get { lock.withLock { has } }
            set { lock.withLock { has = newValue } }
        }
    }

    private static let better: [(String, String)] = [
        ("take out what was decided", "DECIDED: They take the blue boat [3][4]"),
        ("take out who has to do what", "TASK Marek: call the harbor about the parking [5][6]"),
        ("You check one line of meeting notes", "YES"), ("You write the opening", "They take the blue boat. [1]"),
    ]

    private static func drafts(_ model: AppModel, _ check: SafetyTests.Check) async {
        let (store, meetings, settings) = (model.store, model.meetings, model.settings)
        let (polish, room) = (model.models.polish, Room())
        restore(model)
        model.models.polish = .ready
        meetings.isOnDisk = { _ in true }
        meetings.draftPause = 0.02
        meetings.everydayWriter = { _, _, _, _ in .init(text: "## Summary\nA draft.\n\n## Action items\n- Dana: buy the harbor") }
        await meetings.notesModel.pretend(NotesTests.Script(better)) { room.isThere }
        let ids = ["draft-1", "draft-2", "draft-3", "draft-old"]
        for (index, id) in ids.enumerated() {
            NotesTests.add(model, id, NotesTests.talk, title: "Boat \(index)")
            store.updateMeeting(id) {
                $0.createdAt = Date().addingTimeInterval(-Double(id == "draft-old" ? 20 : index + 1) * 86_400)
                $0.details.notes = "## Summary\nOld words.\n\n## Action items\n- Dana: buy the harbor"
            }
        }
        defer {
            restore(model)
            model.models.polish = polish
            meetings.isOnDisk = { NotesModel.isOnDisk($0) }
            meetings.draftPause = 60
            meetings.everydayWriter = nil
            meetings.isOnCall = { false }
            ids.forEach(store.deleteMeeting)
        }
        func wait(_ until: () -> Bool) async { for _ in 0..<500 where !until() { try? await Task.sleep(nanoseconds: 10_000_000) } }
        func meeting(_ id: String) -> Meeting { store.meeting(id)! }
        func isBetter(_ id: String) -> Bool { meetings.isByLargeModel(id) && meeting(id).details.notes?.contains("They take the blue boat") == true }

        // The line.
        check("the line is there when the model is and nobody chose it", meetings.offer(for: meeting("draft-1")) == .better, "")
        meetings.isOnDisk = { _ in false }
        check("and never on a Mac without the model", meetings.offer(for: meeting("draft-1")) == nil, "")
        meetings.isOnDisk = { _ in true }
        meetings.dismissOffer()
        check("dismissed it does not come back", meetings.offer(for: meeting("draft-1")) == nil && meetings.offer(for: meeting("draft-2")) == nil, "")
        settings.chooseNotesModel(NotesModel.choices[0].id) { _ in true }
        check("also not as the second one", meetings.offer(for: meeting("draft-1")) == nil, "")
        restore(model)

        // Yes, while a call is on: it waits.
        meetings.addNote("draft-1", MeetingKind.tasks, "Me: bring the pelican")
        meetings.isOnCall = { true }
        room.isThere = true
        meetings.useBetterNotes("draft-1")
        try? await Task.sleep(nanoseconds: 150_000_000)
        check("one click chooses the model, and a call comes first", settings.largeNotesModel { _ in true } != nil && meetings.isDraft("draft-1") && !isBetter("draft-1"), "")
        check("the page says that better ones follow", MeetingsView.notesOrigin(meeting("draft-1"), isDraft: meetings.isDraft("draft-1"))?.hasPrefix("Draft, better notes follow.") == true, "")
        meetings.isOnCall = { false }
        await wait { isBetter("draft-1") && meetings.working["draft-1"] == nil }
        let notes = meeting("draft-1").details.notes ?? ""
        check("after the call the large model writes them", isBetter("draft-1") && !meetings.isDraft("draft-1") && !notes.contains("buy the harbor"), notes)
        check("what the owner wrote stays", notes.contains("- Me: bring the pelican"), notes)
        check("the page says who wrote them", MeetingsView.notesOrigin(meeting("draft-1"), isDraft: false) == "Written by Gemma 4 26B.", MeetingsView.notesOrigin(meeting("draft-1"), isDraft: false) ?? "")
        check("only this one was written", !isBetter("draft-2") && !meetings.isDraft("draft-2"), "")

        // The last two weeks.
        check("then the last two weeks are offered, and nothing older", meetings.offer(for: meeting("draft-1")) == .recent(2), "\(String(describing: meetings.offer(for: meeting("draft-1"))))")
        meetings.isDictating = { true }
        meetings.writeRecentAgain()
        try? await Task.sleep(nanoseconds: 150_000_000)
        let waited = !isBetter("draft-2") && !isBetter("draft-3")
        meetings.isDictating = { [weak controller = model.controller] in controller?.isBusy ?? false }
        await wait { isBetter("draft-2") && isBetter("draft-3") && meetings.draftWork == nil }
        check("they are written one after another, not while the owner dictates", waited && isBetter("draft-2") && isBetter("draft-3") && !isBetter("draft-old"), "\(waited)")
        check("and the offer is gone", meetings.offer(for: meeting("draft-1")) == nil, "")

        // No room: a draft, that outlives a restart.
        room.isThere = false
        await meetings.writeNotes("draft-old")
        check("without room the everyday model writes a draft", meeting("draft-old").details.notes?.contains("A draft.") == true && meetings.isDraft("draft-old"), meeting("draft-old").details.notes ?? "")
        meetings.draftWork?.cancel()
        await wait { meetings.draftWork == nil }
        try? store.reload()
        check("the mark is there after a restart", meetings.isDraft("draft-old"), "")
        room.isThere = true
        await meetings.refreshStaleNotes()
        await wait { isBetter("draft-old") && meetings.draftWork == nil }
        check("and then it is written again", isBetter("draft-old") && !meetings.isDraft("draft-old"), "")

        // Notes of the large model are not given up for a draft.
        room.isThere = false
        let good = meeting("draft-old").details.notes
        await meetings.writeNotes("draft-old")
        check("a draft never takes the place of better notes", meeting("draft-old").details.notes == good && meetings.isDraft("draft-old") && meeting("draft-old").details.notesStale == true, meeting("draft-old").details.notes ?? "")
        room.isThere = true
        await wait { !meetings.isDraft("draft-old") && meetings.draftWork == nil }
        check("and they are brought up to date later", isBetter("draft-old") && meeting("draft-old").details.notesStale == nil, "")

        // One that comes to nothing does not go on for ever.
        await meetings.notesModel.pretend(NotesTests.Script([], otherwise: "NONE")) { true }
        store.updateMeeting("draft-3") { $0.details.notesModel = nil }
        meetings.waitForLargeModel("draft-3")
        await wait { store.side("draft-3").isDraft == nil && meetings.draftWork == nil }
        check("after three tries the draft stays what it is", store.side("draft-3").isDraft == nil && meeting("draft-3").details.notes != nil && meetings.notesProblem["draft-3"] == nil, "")
        await meetings.notesModel.stopPretending()
        await meetings.notesModel.letGo()
    }

    // MARK: What the review of 4.2 found

    private static func reviewed(_ model: AppModel, _ check: SafetyTests.Check) async {
        let (store, meetings, settings) = (model.store, model.meetings, model.settings)
        let polish = model.models.polish
        restore(model)
        model.models.polish = .ready
        meetings.isOnDisk = { _ in true }
        meetings.draftPause = 0.02
        let everyday = "## Summary\nEveryday words."
        meetings.everydayWriter = { _, _, _, _ in .init(text: everyday) }
        settings.chooseNotesModel(NotesModel.choices[0].id) { _ in true }
        settings[.notesOffer] = .over
        defer {
            restore(model)
            model.models.polish = polish
            meetings.isOnDisk = { NotesModel.isOnDisk($0) }
            meetings.draftPause = 60
            meetings.everydayWriter = nil
        }
        func wait(_ until: () -> Bool) async { for _ in 0..<500 where !until() { try? await Task.sleep(nanoseconds: 10_000_000) } }
        func add(_ id: String, _ notes: String?, _ talk: [(String, String)] = NotesTests.talk) {
            NotesTests.add(model, id, talk)
            store.updateMeeting(id) { $0.createdAt = Date().addingTimeInterval(-86_400); $0.details.notes = notes }
        }
        func remove(_ id: String) {
            store.deleteTodos(Set(store.todos.filter { $0.meetingID == id }.map(\.id)))
            store.deleteMeeting(id)
        }

        // W20: only maybes.
        let doubting = [("take out who has to do what", "TASK Marek: call the harbor about the parking [5][6]"), ("You check one line of meeting notes", "NO")]
        add("w20", "## Summary\nGood words.")
        await meetings.notesModel.pretend(NotesTests.Script(doubting)) { true }
        meetings.waitForLargeModel("w20")
        await wait { store.side("w20").isDraft == nil && meetings.draftWork == nil }
        check("W20: notes are not wiped when the large model has only maybes", store.meeting("w20")?.details.notes == "## Summary\nGood words." && store.side("w20").isDraft == nil, store.meeting("w20")?.details.notes ?? "gone")
        remove("w20")

        // W21: nothing found, and no notes yet.
        add("w21", nil)
        await meetings.notesModel.pretend(NotesTests.Script([], otherwise: "NONE")) { true }
        await meetings.writeNotes("w21")
        check("W21: a meeting where the large model finds nothing gets everyday notes", store.meeting("w21")?.details.notes == everyday && !meetings.isDraft("w21") && meetings.notesProblem["w21"] == nil, store.meeting("w21")?.details.notes ?? meetings.notesProblem["w21"] ?? "none")
        store.updateMeeting("w21") { ($0.details.notes, $0.details.notesModel) = ("## Summary\nBetter.", NotesModel.choices[0].id) }
        await meetings.writeNotes("w21")
        check("and notes of the large model stay", store.meeting("w21")?.details.notes == "## Summary\nBetter." && meetings.notesProblem["w21"] != nil, store.meeting("w21")?.details.notes ?? "")
        remove("w21")
        add("w21-own", nil)
        meetings.typeOwnNotes("w21-own", "life vests!")
        meetings.placeOwnNotes("w21-own")
        await meetings.writeNotes("w21-own")
        let own = store.meeting("w21-own")?.details.notes ?? ""
        check("with only typed lines they come below them", own.contains("- life vests!") && own.contains("Everyday words."), own)
        remove("w21-own")

        // Y2: a name given after everyday notes.
        add("y2", nil)
        store.updateMeeting("y2") { $0.details.speakerNames["s2"] = nil }
        meetings.everydayWriter = { _, prompt, _, _ in .init(text: "## Summary\n\(prompt.contains("\nMarek: ") ? "Marek" : "Speaker 2") knows the boats.") }
        await meetings.writeNotes("y2")
        let unnamed = store.meeting("y2")?.details.notes ?? ""
        store.updateMeeting("y2") { $0.details.speakerNames["s2"] = "Marek" }
        meetings.renameInNotes("y2")
        await wait { meetings.working["y2"] == nil }
        check("Y2: a name reaches everyday notes, also when the large model finds nothing", unnamed.contains("Speaker 2") && store.meeting("y2")?.details.notes == "## Summary\nMarek knows the boats." && meetings.notesProblem["y2"] == nil && store.meeting("y2")?.details.notesStale == nil && !meetings.isDraft("y2"), "\(store.meeting("y2")?.details.notes ?? "") \(meetings.notesProblem["y2"] ?? "")")
        meetings.everydayWriter = { _, _, _, _ in .init(text: everyday) }
        remove("y2")

        // Y1: a line that was taken out hides no other one.
        func line(_ id: String, _ section: String, _ text: String, _ state: NoteLine.State = .written) -> NoteLine { NoteLine(id: id, section: section, text: text, state: state, sources: state == .written ? ["x"] : []) }
        func left(_ old: NoteLine, _ new: [String]) -> [String] {
            MeetingSide.merged(new.enumerated().map { line("n\($0)", old.section, $1) }, keeping: [old], places: [old.id: ["x"]]).filter(\.isShown).map(\.text)
        }
        check("Y1: the red boat taken out does not hide the blue one", left(line("o", MeetingKind.decisions, "They take the red boat", .hidden), ["They take the blue boat"]) == ["They take the blue boat"], "")
        let print = line("o", MeetingKind.tasks, "Me: print the harbor contract", .hidden)
        check("and two tasks that fit both stay", left(print, ["Me: sign the harbor contract", "Me: copy the harbor contract"]).count == 2 && left(print, ["Me: sign the harbor contract"]).isEmpty, "\(left(print, ["Me: sign the harbor contract", "Me: copy the harbor contract"]))")

        // Y3: the field that takes over is typed into, not over.
        let typedSoFar = "They take the red boat, Ana"
        let window = SelfTest.stage(AnyView(NoteField(text: .constant(typedSoFar), prompt: "", save: {}, cancel: {}).padding()), size: NSSize(width: 500, height: 80))
        try? await Task.sleep(nanoseconds: 100_000_000)
        func field(_ view: NSView?) -> NSTextField? { view as? NSTextField ?? view?.subviews.lazy.compactMap { field($0) }.first }
        // A hidden window has no keyboard, so the focus is given by hand, the way SwiftUI does it.
        if let text = field(window.contentView) { window.makeFirstResponder(text) }
        let editor = window.firstResponder as? NSTextView
        let selected = editor?.selectedRange().length
        for _ in 0..<40 where editor?.selectedRange().length != 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
        check("Y3: the field that gets the focus has its cursor at the end, and nothing selected", selected == typedSoFar.utf16.count && editor?.selectedRange() == NSRange(location: typedSoFar.utf16.count, length: 0), "\(selected ?? -1) \(editor.map { "\($0.selectedRange())" } ?? "no focus")")
        window.orderOut(nil)

        // W22: typing while the notes are written again.
        add("w22", nil)
        meetings.takePlainNotes("w22", "## Decisions\n- They take the red boat", model: nil)
        let typed = meetings.noteLines(store.meeting("w22")!)[0]
        await meetings.notesModel.pretend(NotesTests.Script(better)) { true }
        await meetings.writeNotes("w22")
        meetings.editNote("w22", typed.id, "They take the red boat, Ana pays", in: MeetingKind.decisions, was: typed.text)
        let after = store.meeting("w22")?.details.notes ?? ""
        check("W22: what was being typed when the notes changed is saved as a line", after.contains("blue boat") && after.contains("- They take the red boat, Ana pays"), after)
        remove("w22")

        // W23: Sotto went down three times while the large model wrote.
        final class Count: @unchecked Sendable { var number = 0 }
        struct Counting: AnswerModel {
            let count: Count
            func stream(instructions: String, prompt: String, maxTokens: Int, timeout: Double, onText: @escaping @Sendable (String) async -> Void) async throws {
                count.number += 1
                await onText("NONE")
            }
        }
        let count = Count()
        await meetings.notesModel.pretend(Counting(count: count)) { true }
        add("w23", nil)
        store.updateSide("w23") { $0.draftTries = 3 }
        store.updateMeeting("w23") { $0.details.notesStale = true }
        await meetings.refreshStaleNotes()
        await wait { meetings.draftWork == nil }
        check("W23: after three times the large model is not begun again at a start", count.number == 0 && store.meeting("w23")?.details.notes == everyday && !meetings.isDraft("w23"), "\(count.number)")
        store.updateMeeting("w23") { $0.details.notes = nil }
        store.updateSide("w23") { $0.draftTries = 1 }
        var during: Int?
        let watch = Task { @MainActor in while during == nil, !Task.isCancelled { if count.number > 0 { during = store.side("w23").draftTries }; await Task.yield() } }
        await meetings.writeNotes("w23")
        watch.cancel()
        check("and every beginning is counted before it", during == 2 || during == nil && count.number > 0 && store.side("w23").draftTries == nil, "\(during ?? -1)")
        store.updateSide("w23") { $0.draftTries = 3 }
        count.number = 0
        meetings.writeAgain("w23")
        await wait { meetings.working["w23"] == nil }
        check("Write Again begins from zero", count.number > 0, "")
        remove("w23")

        // W24: the owner's ticks, noes and removals outlive another verb.
        let talk = [("Dana", "Can you send Ana the contract by Friday?"), ("Me", "Yes, I will send Ana the contract by Friday."), ("Dana", "And the paint for the fence?"), ("Me", "I will order the nails and the paint for the fence."), ("Dana", "Marek, can you call the harbor about the parking?"), ("Marek", "Sure, I will call the harbor about the parking.")]
        for (index, way) in ["ticked", "removed", "put off", "taken out of the notes"].enumerated() {
            let id = "w24-\(index)"
            add(id, nil, talk)
            meetings.takePlainNotes(id, "## Action items\n- Me: send Ana the contract\n- Me: order the paint for the fence\n- Marek: call the harbor about the parking", model: nil)
            let list = TodoList(store: store, settings: settings)
            list.mayWrite = { true }
            await list.sync()
            guard let one = (list.open + list.maybe).first(where: { $0.text == "Send Ana the contract" }) else { check("W24: the task is there", false, "\(list.open.map(\.text)) \(list.maybe.map(\.text))"); remove(id); continue }
            switch index {
            case 0: list.setDone(true, one); meetings.setTick(id, "Marek: call the harbor about the parking", true)
            case 1: list.notTask(one)
            case 2: list.putOff(one, .nextWeek)
            default: meetings.hideNote(id, meetings.noteLines(store.meeting(id)!).first { $0.text.contains("contract") }!.id)
            }
            await list.sync()
            // Something heard is a maybe of its own, also without the line of the notes.
            let already = Set((list.open + list.maybe + list.older).map(\.text))
            // As the large model puts it, with the lines it rests on.
            await meetings.notesModel.pretend(NotesTests.Script([
                ("take out who has to do what", "TASK Me: email the contract to Ana by Friday [1][2]\nTASK Me: order the nails for the fence [4]\nTASK Marek: phone the harbor about the parking [5][6]"),
                ("You check one line of meeting notes", "YES"),
            ])) { true }
            await meetings.writeNotes(id)
            // The checks may put a word of their own in its place: what counts here is what is saved.
            store.updateSide(id) { side in
                let made = [("Me: email the contract to Ana by Friday", ["\(id)-1", "\(id)-2"]), ("Me: order the nails for the fence", ["\(id)-4"]), ("Marek: phone the harbor about the parking", ["\(id)-5", "\(id)-6"])]
                let old = side.lines ?? []
                let fresh = made.map { NoteLine(id: UUID().uuidString, section: MeetingKind.tasks, text: $0.0, sources: $0.1) }
                side.lines = MeetingSide.merged(fresh, keeping: old, places: Dictionary(uniqueKeysWithValues: old.map { ($0.id, ["\(id)-2"]) }))
            }
            meetings.showNotes(id)
            meetings.keepTicksNow(id)
            await list.sync()
            let shown = (list.open + list.maybe + list.older).map(\.text)
            check("W24: \(way) stays \(way) when the notes say email instead of send", !shown.contains { $0.contains("contract") && !already.contains($0) } && store.meeting(id)?.details.notes?.contains("contract") == (index < 3), "\(shown) \(already)")
            if index < 3 { check("and is in no list twice", !shown.contains { $0.contains("contract") }, "\(shown)") }
            check("and another thing for the fence is not hidden by it", shown.contains { $0.contains("nails") }, "\(shown)")
            if index == 0 { check("a tick of somebody else stays, too", meetings.tick(id, "Marek: phone the harbor about the parking") != nil, "\(store.meeting(id)?.details.done?.map(\.text) ?? [])") }
            remove(id)
        }
        check("paint is not nails, whatever the line", !TodoText.isOtherVerb("order the paint for the fence", "order the nails for the fence") && TodoText.isOtherVerb("send Ana the contract", "email the contract to Ana by Friday") && !TodoText.isOtherVerb("send Ana the contract", "email the contract to Bo"), "")

        check("the same task back word for word hides no other one", left(print, ["Me: print the harbor contract", "Me: sign the harbor contract"]) == ["Me: sign the harbor contract"], "")

        // W25: loaded is not room when the Mac runs short.
let short = Box(.init(pressure: 1, free: 30, available: 40), isAway: false)
        await meetings.notesModel.pretend(NotesTests.Script([]), on: { short.mac })
        _ = await meetings.notesModel.prepareLarge(NotesModel.choices[0])
        let goesOn = await meetings.notesModel.isFree(for: NotesModel.choices[0])
        short.mac.pressure = 2
        let stillGoesOn = await meetings.notesModel.isFree(for: NotesModel.choices[0])
        check("W25: a loaded model does not go on under memory pressure", goesOn && !stillGoesOn, "")
        await meetings.notesModel.letGo()

        // W26: a model that does not load.
        add("w26", "## Summary\nGood words.")
        await meetings.notesModel.pretend(NotesTests.Script([]), loads: false) { true }
        meetings.waitForLargeModel("w26")
        await wait { store.side("w26").isDraft == nil && meetings.draftWork == nil }
        check("W26: a model that cannot be loaded is tried three times, not for ever", store.side("w26").isDraft == nil && store.meeting("w26")?.details.notes == "## Summary\nGood words.", "\(store.side("w26").draftTries ?? -1)")
        store.updateSide("w26") { $0.isDraft = nil }
        await wait { meetings.draftWork == nil }
        remove("w26")
        await meetings.notesModel.stopPretending()
        await meetings.notesModel.letGo()

        check("W42: the offer says what it does", MeetingController.Offer.better.words.contains("later meetings") && !MeetingController.Offer.better.words.contains("ready"), "")
    }

    // MARK: Room when nobody is there

    /// A made-up Mac, and whether somebody works at it.
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var state: (mac: NotesModel.Mac, isAway: Bool)
        init(_ mac: NotesModel.Mac, isAway: Bool) { state = (mac, isAway) }
        var mac: NotesModel.Mac {
            get { lock.withLock { state.mac } }
            set { lock.withLock { state.mac = newValue } }
        }
        var isAway: Bool {
            get { lock.withLock { state.isAway } }
            set { lock.withLock { state.isAway = newValue } }
        }
    }

    /// Takes its time, so that something can happen meanwhile.
    private struct Slow: AnswerModel {
        let script: NotesTests.Script
        func stream(instructions: String, prompt: String, maxTokens: Int, timeout: Double, onText: @escaping @Sendable (String) async -> Void) async throws {
            try await Task.sleep(nanoseconds: 250_000_000)
            try await script.stream(instructions: instructions, prompt: prompt, maxTokens: maxTokens, timeout: timeout, onText: onText)
        }
    }

    private static func nobodyThere(_ model: AppModel, _ check: SafetyTests.Check) async {
        // An evening on a Mac with 48 GB: 21 free, 68 of 100 to be had.
        let evening = NotesModel.Mac(pressure: 1, free: 20.6, available: 32.6)
        let size = NotesModel.choices[0].size
        check("while somebody works only what is free counts", !evening.hasRoom(for: size, isAlone: false) && NotesModel.Mac(pressure: 1, free: 21, available: 21).hasRoom(for: size, isAlone: false), "")
        check("when nobody does, macOS may make room", evening.hasRoom(for: size, isAlone: true), "")
        check("but 12 GB have to be left, and no pressure", !NotesModel.Mac(pressure: 1, free: 10, available: 29).hasRoom(for: size, isAlone: true) && !NotesModel.Mac(pressure: 2, free: 20, available: 40).hasRoom(for: size, isAlone: true), "")
        check("nobody is there after ten minutes, or behind a locked screen", !Presence.isAway(idle: 599, isLocked: false) && Presence.isAway(idle: 600, isLocked: false) && Presence.isAway(idle: 31, isLocked: true) && !Presence.isAway(idle: 1, isLocked: true), "")

        let (store, meetings, settings) = (model.store, model.meetings, model.settings)
        let (polish, id, box) = (model.models.polish, "nobody", Box(evening, isAway: false))
        let (large, before) = (NotesModel.choices[0], "## Summary\nA draft.")
        restore(model)
        model.models.polish = .ready
        meetings.isOnDisk = { _ in true }
        meetings.draftPause = 0.05
        meetings.isAway = { box.isAway }
        settings.chooseNotesModel(large.id) { _ in true }
        settings[.notesOffer] = .over
        NotesTests.add(model, id, NotesTests.talk)
        store.updateMeeting(id) { $0.createdAt = Date().addingTimeInterval(-3_600); $0.details.notes = before }
        defer {
            restore(model)
            model.models.polish = polish
            meetings.isOnDisk = { NotesModel.isOnDisk($0) }
            meetings.draftPause = 60
            meetings.isAway = { Presence.isAway }
            store.deleteMeeting(id)
        }
        func wait(_ seconds: Double = 8, _ until: () async -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if await until() { return true }; try? await Task.sleep(nanoseconds: 10_000_000) }
            return false
        }
        func isIn() async -> Bool { await meetings.notesModel.modelID == large.id }
        await meetings.notesModel.pretend(Slow(script: NotesTests.Script(better)), on: { box.mac })
        meetings.waitForLargeModel(id)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let isEarly = await isIn()
        check("a draft waits while somebody works and there is no room", !isEarly && meetings.isDraft(id), "")
        func hasGone(_ seconds: Double) async -> Bool {
            await wait(seconds) {
                let isIn = await isIn()
                return !isIn && meetings.working[id] == nil
            }
        }
        func hasBegun() async -> Bool {
            await wait {
                let isIn = await isIn()
                return isIn && meetings.working[id] != nil
            }
        }

        box.isAway = true
        let began = await hasBegun()
        box.isAway = false
        let back = Date()
        let isGone = await hasGone(3)
        let took = Date().timeIntervalSince(back)
        check("it begins when nobody is there, and goes at once when somebody comes back", began && isGone && took < 1.5, "\(began) \(isGone) \(took)")
        check("the draft and its tries stay for the next time", meetings.isDraft(id) && store.meeting(id)?.details.notes == before && store.side(id).draftTries ?? 0 == 0, "\(store.side(id).draftTries ?? -1)")

        box.isAway = true
        await meetings.notesModel.rest(for: 1)
        let again = await hasBegun()
        // Loading makes the Mac short for a moment.
        box.mac.pressure = 2
        try? await Task.sleep(nanoseconds: 700_000_000)
        let stayed = await isIn()
        box.mac.pressure = 4
        let isGoneToo = await hasGone(3)
        check("a moment under pressure, as every load makes one, changes nothing", again && stayed, "\(again) \(stayed)")
        check("it goes, too, when the Mac runs short", again && isGoneToo, "")
        box.mac.pressure = 1
        try? await Task.sleep(nanoseconds: 300_000_000)
        let rests = await isIn()
        check("and it is not loaded again right after that", !rests && meetings.isDraft(id), "")
        let third = await hasBegun()
        meetings.isOnCall = { true }
        let isGoneAgain = await hasGone(3)
        check("and when a call begins", third && isGoneAgain, "")
        meetings.isOnCall = { false }

        let isWritten = await wait(20) { meetings.isByLargeModel(id) && meetings.working[id] == nil }
        check("left alone the draft is written again by itself", isWritten, store.meeting(id)?.details.notes ?? "")
        let stays = await isIn()
        box.isAway = false
        let isLeft = await hasGone(2)
        check("after the last notes it does not stay for a minute when somebody comes back", stays && isLeft, "\(stays)")

        // Also with enough free: what was loaded while nobody was there goes when somebody comes.
        box.mac.free = 25
        box.isAway = true
        meetings.waitForLargeModel(id)
        let fourth = await hasBegun()
        let wasLent = await meetings.notesModel.isBorrowed
        box.isAway = false
        // It may begin again at once, beside somebody who works: then by the rule for that.
        let isLent = await wait(3) { !(await meetings.notesModel.isBorrowed) }
        check("what was loaded while nobody was there is given back, however much was free", fourth && wasLent && isLent, "\(fourth) \(wasLent) \(isLent)")
        let goesOn = await wait(20) { !meetings.isDraft(id) && meetings.working[id] == nil }
        check("with enough memory free it goes on beside somebody who works", goesOn, "")
        meetings.isDictating = { true }
        box.isAway = true
        let busy = meetings.isAlone
        meetings.isDictating = { [weak controller = model.controller] in controller?.isBusy ?? false }
        check("a dictation is somebody", !busy && meetings.isAlone, "")
        _ = await wait { meetings.draftWork == nil }
        await meetings.notesModel.rest(for: 1_800)
        await meetings.notesModel.stopPretending()
        await meetings.notesModel.letGo()
    }

    // MARK: Copy for AI and the Markdown file

    private static func shared(_ model: AppModel, _ check: SafetyTests.Check) async {
        let (store, meetings, settings) = (model.store, model.meetings, model.settings)
        let (fm, id, polish) = (FileManager.default, "shared-truth", model.models.polish)
        let folder = Paths.root.appendingPathComponent("shared-truth", isDirectory: true)
        restore(model)
        model.models.polish = .ready
        settings.meetingExportFolderPath = folder.path
        let notes = "## Summary\nA trip.\n\n## Action items\n- Marek: call the harbor about the parking\n- Me: paint the red boat\n- Dana: hire a band for the boat\n\n## Open questions\n- When is high tide"
        meetings.everydayWriter = { _, _, _, _ in .init(text: notes) }
        NotesTests.add(model, id, NotesTests.talk)
        defer {
            store.deleteTodos(Set(store.todos.filter { $0.meetingID == id }.map(\.id)))
            store.deleteMeeting(id)
            meetings.everydayWriter = nil
            model.models.polish = polish
            settings.meetingExportFolderPath = ""
            try? fm.removeItem(at: folder)
        }
        func files() -> [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func text(_ name: String?) -> String { name.flatMap { try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) } ?? "" }
        func written() -> Date? { files().first.flatMap { try? fm.attributesOfItem(atPath: folder.appendingPathComponent($0).path)[.modificationDate] as? Date } }
        let apart = "### Action items\n- Marek: call the harbor about the parking\n\n### Open questions\n- When is high tide\n\n### Maybe\nNot confirmed: nobody was clearly heard to take these on.\n\n- Me: paint the red boat\n- Dana: hire a band for the boat\n\n## Transcript"

        meetings.rewriteNotes(id)
        for _ in 0..<500 where meetings.working[id] != nil || files().isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        check("the Markdown file has doubtful tasks under Maybe the first time it is written", files().count == 1 && text(files().first).contains(apart), text(files().first))
        check("Copy for AI says the same", meetings.markdown(id) == text(files().first), "")
        let first = written()
        await model.todos.sync()
        try? await Task.sleep(nanoseconds: 300_000_000)
        check("and it is not written twice", written() == first, "")
        let page = TodoFinder.taskRows(notes).filter { model.todos.isMaybe($0, in: id) }
        check("the page has the same maybes", Set(page) == meetings.maybeTasks(store.meeting(id)!) && page.count == 2, "\(page)")

        // Yes on Home, and a tick on the page.
        if let one = model.todos.maybe.first(where: { $0.text == "Paint the red boat" }) ?? model.todos.older.first(where: { $0.text == "Paint the red boat" }) { model.todos.keep(one) }
        let kept = text(files().first)
        check("yes on Home reaches the file", files().count == 1 && kept.contains("parking\n- Me: paint the red boat\n") && kept.contains("take these on.\n\n- Dana"), kept)
        meetings.setTick(id, "Dana: hire a band for the boat", true)
        check("so does a tick, and nothing is left under Maybe", files().count == 1 && !text(files().first).contains("### Maybe"), text(files().first))
        meetings.setTick(id, "Dana: hire a band for the boat", false)

        // Somebody wrote into it.
        let mine = files()[0]
        try? (text(mine) + "my own remark").write(to: folder.appendingPathComponent(mine), atomically: true, encoding: .utf8)
        let before = text(mine)
        meetings.setTick(id, "Dana: hire a band for the boat", true)
        check("a file somebody edited is left alone, and a tick makes no second one", files() == [mine] && text(mine) == before, "\(files())")

        // One list for all, as before, when the list of what is to do is off.
        settings.setOn(.todoList, false)
        check("with the list off it is as it was", meetings.markdown(id)?.contains("### Maybe") == false && meetings.markdown(id)?.contains("- Dana: hire a band") == true, "")
        settings.setOn(.todoList, true)
        check("notes without a doubt stay letter by letter", MeetingNotes.apart(notes, []).sure == notes && MeetingNotes.apart(notes, ["Nobody: nothing"]).sure == notes, "")
        let gone = MeetingNotes.apart(notes, Set(TodoFinder.taskRows(notes)))
        check("a heading with only maybes goes", gone.sure == "## Summary\nA trip.\n\n## Open questions\n- When is high tide" && gone.maybe.count == 3, gone.sure)
    }

    // MARK: One truth for tasks

    private static func tasks(_ model: AppModel, _ check: SafetyTests.Check) async {
        let (store, meetings) = (model.store, model.meetings)
        let id = "task-truth"
        NotesTests.add(model, id, NotesTests.talk)
        store.updateMeeting(id) { $0.createdAt = Date().addingTimeInterval(-3_600) }
        defer { store.deleteMeeting(id) }
        let list = TodoList(store: store, settings: model.settings)
        list.mayWrite = { true }
        // As checked notes leave them: every line has its sources, and two of the tasks are nobody's.
        let rows = [("Marek: call the harbor about the parking", [5, 6]), ("Marek: hire a band for the boat", [7, 8]), ("Me: bring the lunch for everyone", [11]), ("Me: paint the red boat", [2])]
        func write(_ rows: [(String, [Int])]) {
            store.updateSide(id) {
                $0.lines = [NoteLine(id: "s", section: MeetingKind.summary, text: "A trip.")] + rows.enumerated().map { NoteLine(id: "\(rows.count)-\($0)", section: MeetingKind.tasks, text: $1.0, sources: $1.1.map { "\(id)-\($0)" }) }
            }
            meetings.showNotes(id)
        }
        write(rows)
        await list.sync()
        check("no task is certain because its writer says so", list.open.contains { $0.text == "Bring the lunch for everyone" } && !list.open.contains { $0.text.contains("red boat") } && list.maybe.contains { $0.text.contains("red boat") }, "\(list.open.map(\.text)) \(list.maybe.map(\.text))")
        check("the meeting page has the same answer as Home", rows.map { list.isMaybe($0.0, in: id) } == [false, true, false, true], "\(rows.map { list.isMaybe($0.0, in: id) })")
        let copied = MeetingsView.plainNotes(store.meeting(id)!.details.notes!) { list.isMaybe($0, in: id) }
        check("and so has a copy", copied.hasSuffix("\n\nMaybe\n- Marek: hire a band for the boat\n- Me: paint the red boat"), copied)
        let book = PeopleBook(terms: store.terms, ownName: model.settings.meetingName)
        if let marek = book.person(named: "Marek") {
            let page = store.index.pageNow(marek, book)
            let mine = page.open.filter { $0.meetingID == id && $0.origin == .notes }
            check("a maybe is in no count on somebody else's page", mine.count == 2 && mine.filter { !list.isMaybe($0) }.map(\.text) == ["call the harbor about the parking"], "\(mine.map(\.text))")
        }
        let people = await store.index.people().map { MeetingQuestion.Person(key: $0.id, name: $0.name) }
        let question = MeetingQuestion("What does Marek have to do?", people: people, now: Date(), isOrdinary: English.isOrdinary)
        let (before, after) = (await store.index.evidence(for: question, base: SearchFilter()), await store.index.evidence(for: question, base: SearchFilter(), doubts: await list.doubtsNow()))
        func has(_ evidence: AskEvidence, _ text: String) -> Bool { evidence.lines.contains { $0.hit.item == "m:" + id && $0.hit.field == .note && $0.text.contains(text) } }
        check("a maybe is no evidence for an answer", has(before, "hire a band") && !has(after, "hire a band") && has(after, "call the harbor"), "\(after.lines.map(\.text))")

        // Yes on Home counts on the page, too.
        if let one = list.maybe.first(where: { $0.text.contains("red boat") }) { list.keep(one) }
        check("yes to a maybe holds on every page", !list.isMaybe(rows[3].0, in: id), "")
        let mine = MeetingQuestion("Who paints the red boat?", people: people, now: Date(), isOrdinary: English.isOrdinary)
        let kept = await store.index.evidence(for: mine, base: SearchFilter(), doubts: await list.doubtsNow())
        check("W28: and in answers", has(kept, "paint the red boat"), "\(kept.lines.map(\.text))")

        // New notes without the lunch: gone from the open list. What the owner said yes to stays.
        store.updateMeeting(id) { $0.details.dictated = ["\(id)-11"] }
        write([rows[0]])
        await list.sync()
        check("what new notes do not have leaves the open list", !list.open.contains { $0.text.contains("lunch") } && list.older.contains { $0.text.contains("lunch") }, "\(list.open.map(\.text))")
        check("unless the owner has touched it", list.open.contains { $0.text.contains("red boat") }, "\(list.open.map(\.text))")
        store.updateMeeting(id) { $0.details.dictated = nil }
        write(rows)
        await list.sync()
        check("back in the notes it is back in the list", list.open.contains { $0.text.contains("lunch") }, "\(list.open.map(\.text)) \(list.older.map(\.text))")
        store.deleteTodos(Set(store.todos.filter { $0.meetingID == id }.map(\.id)))
    }
}
