import Foundation
import MLX

/// Whether the model for notes is on this Mac, and the whole way with the real one.
@MainActor
enum NotesModelTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) {
        let fm = FileManager.default
        let folder = Paths.root.appendingPathComponent("notes-model", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }

        let hub = folder.appendingPathComponent("hub/models--mlx-community--gemma-4-e4b-it-4bit")
        let snapshot = hub.appendingPathComponent("snapshots/abc")
        try? fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try? fm.createDirectory(at: hub.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try? Data("abc".utf8).write(to: hub.appendingPathComponent("refs/main"))
        for name in ["config.json", "tokenizer.json", "tokenizer_config.json", "a.safetensors"] { try? Data("x".utf8).write(to: snapshot.appendingPathComponent(name)) }
        try? Data(#"{"metadata":{"total_size":9},"weight_map":{"one":"a.safetensors","two":"b.safetensors"}}"#.utf8).write(to: snapshot.appendingPathComponent("model.safetensors.index.json"))
        let small = "mlx-community/gemma-4-e4b-it-4bit"
        let at = folder.appendingPathComponent("hub")
        check("a model with a part missing is not ready", !NotesModel.isOnDisk(small, folder: at), "")
        try? Data("x".utf8).write(to: snapshot.appendingPathComponent("b.safetensors"))
        check("nor is one with a file cut off", !NotesModel.isOnDisk(small, folder: at), "")
        try? Data("12345678".utf8).write(to: snapshot.appendingPathComponent("b.safetensors"))
        check("with all parts it is", NotesModel.isOnDisk(small, folder: at) && !NotesModel.isOnDisk(NotesModel.choices[0].id, folder: at), "")
    }

    /// `--selftest --notes-model-path`: the whole way with the real files of the
    /// 26B, as one click in Settings would go, on one public meeting.
    static func wholeWay(_ model: AppModel, check: SafetyTests.Check) async {
        let (settings, store, meetings) = (model.settings, model.store, model.meetings)
        func gb() -> Double { NotesBench.memory().now }
        guard let one = NotesBench.cases("dev", input: "words").first(where: { $0.id == SelfTest.argument(after: "--meeting-id") ?? "ES2011b" }) else { return check("a public meeting", false, "") }
        check("the model is ready and not chosen", settings.readyNotesModel?.id == NotesModel.choices[0].id && settings[.notesModel].isEmpty && !settings.isOn(.checkedNotes), "")
        await model.loadPolishModel()
        check("the cleanup model is loaded, as in the app", model.models.polish == .ready, "")
        let start = gb()
        _ = try? store.beginMeeting(id: one.id, micFile: "none", systemFile: "none")
        for segment in one.segments { store.addSegment(segment) }
        store.updateMeeting(one.id) {
            $0.createdAt = one.meeting.createdAt
            $0.details.speakerNames = one.meeting.details.speakerNames
            $0.status = .done
            $0.duration = one.segments.map(\.end).max() ?? 0
        }
        settings.turn(.checkedNotes, on: true)
        check("one click chooses the model and turns checked notes on", settings[.notesModel] == NotesModel.choices[0].id && settings.isOn(.checkedNotes), "")
        print(String(format: "before: %.1f GB in this process, %.1f GB free on the Mac, pressure %d", start, NotesModel.freeMemory(), NotesModel.pressure))
        // What it does to the rest of the Mac, a few times a second.
        var stage = "before"
        var seen: [(stage: String, pressure: Int32, level: Int32, free: Double, swap: Double)] = []
        var peak = start
        var loadedAfter: Double?
        let began = Date()
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                peak = max(peak, gb())
                let isIn = await meetings.notesModel.modelID == NotesModel.choices[0].id
                if stage == "loading", isIn { stage = "writing" }
                seen.append((stage, NotesModel.pressure, NotesModel.level, NotesModel.freeMemory(), NotesModel.swapUsed))
                if loadedAfter == nil, await meetings.notesModel.modelID == NotesModel.choices[0].id { loadedAfter = Date().timeIntervalSince(began) }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        // During a call: the everyday model writes a draft.
        meetings.isOnCall = { true }
        meetings.rewriteNotes(one.id)
        while meetings.working[one.id] != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        let draftTook = Date().timeIntervalSince(began)
        check("during a call it is a draft of the everyday model", meetings.isDraft(one.id) && !meetings.isByLargeModel(one.id) && store.meeting(one.id)?.details.notes != nil, store.meeting(one.id)?.details.notesModel ?? "nothing")
        // The call is over. Nobody clicks anything from here on.
        let over = Date()
        meetings.isOnCall = { false }
        var (started, room): (Date?, Double) = (nil, 0)
        print(String(format: "somebody at the Mac: %@, %.0f s since the last key", Presence.isAway ? "no" : "yes", Presence.idle))
        let patience = (SelfTest.argument(after: "--patience").flatMap(Double.init) ?? 9) * 60
        while !meetings.isByLargeModel(one.id) || meetings.working[one.id] != nil, Date().timeIntervalSince(over) < patience {
            if started == nil, meetings.working[one.id] != nil { (started, room, stage) = (Date(), NotesModel.freeMemory(), "loading") }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let took = Date().timeIntervalSince(started ?? over)
        check("the draft was written again by itself", started != nil && !meetings.isDraft(one.id) && meetings.isByLargeModel(one.id), started == nil ? "no room for it" : meetings.notesProblem[one.id] ?? "")
        print(String(format: "draft after %.1f s, begun again %.0f s after the call with %.1f GB free", draftTook, (started ?? Date()).timeIntervalSince(over), room))
        let used = store.meeting(one.id)?.details.notesModel ?? "nothing"
        check("the 26B wrote the notes", used == NotesModel.choices[0].id && store.side(one.id).lines?.contains { !$0.sources.isEmpty } == true, "\(used) \(meetings.notesProblem[one.id] ?? "")")
        let words = one.segments.reduce(0) { $0 + $1.text.wordCount }
        print(String(format: "%@: %d words, %.0f minutes of talk, loaded after %.1f s, notes after %.1f s, at most %.1f GB", one.id, words, (store.meeting(one.id)?.duration ?? 0) / 60, (loadedAfter ?? 0) - (started ?? began).timeIntervalSince(began), took, peak))
        print("borrowed: \(await meetings.notesModel.isBorrowed)")
        stage = "kept"
        // One minute later it is let go by itself.
        let left = Date()
        while Date().timeIntervalSince(left) < 75, await meetings.notesModel.modelID == NotesModel.choices[0].id { try? await Task.sleep(nanoseconds: 500_000_000) }
        stage = "after"
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        watch.cancel()
        for stage in ["before", "loading", "writing", "kept", "after"] {
            let some = seen.filter { $0.stage == stage }
            guard let first = some.first, let last = some.last else { continue }
            print(String(format: "%@: pressure at most %d, macOS can free at least %d%% (%d%% at the end), free at least %.1f GB, swap %.2f to %.2f GB (most %.2f)", stage, some.map(\.pressure).max()!, some.map(\.level).min()!, last.level, some.map(\.free).min()!, first.swap, last.swap, some.map(\.swap).max()!))
        }
        let end = gb()
        print("MLX: \(MLX.Memory.activeMemory / 1_048_576) MB in use, \(MLX.Memory.cacheMemory / 1_048_576) MB kept for later")
        print(String(format: "let go after %.0f s: %.1f GB in this process, %.1f GB free on the Mac", Date().timeIntervalSince(left), end, NotesModel.freeMemory()))
        check("the memory is given back", end < start + 1.5, String(format: "%.1f GB, was %.1f", end, start))
        print("\n" + (store.meeting(one.id)?.details.notes ?? ""))
        // Public talk, and which lines each decision rests on.
        for line in store.side(one.id).lines ?? [] where line.section == MeetingKind.decisions { print("\(line.text)  \(line.sources.map { $0.components(separatedBy: "-").last ?? "" })") }
    }
}
