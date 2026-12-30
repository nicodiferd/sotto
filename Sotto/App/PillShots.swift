import SwiftUI

/// Every state of the pill, drawn from stand-ins, without a microphone and
/// without showing a window: `--selftest --pill-snapshot <dir>`.
@MainActor
enum PillShots {
    /// Loudness as it looks while somebody talks.
    static func levels(_ loudness: Float, count: Int = 26) -> [Float] {
        (0..<count).map { index in
            let wave = abs(sin(Float(index) * 0.9)) * 0.6 + abs(sin(Float(index) * 0.37 + 1)) * 0.4
            return min(1, max(0.04, wave * loudness))
        }
    }

    static let longProblem =
        "The microphone \"Maximiliana's AirPods Pro Max (2nd generation)\" could not be opened: the device is in use by another application"

    /// One of each, by name. The clock stands still at 0:07 in a render.
    static func faces(now: Date = Date()) -> [(name: String, face: PillFace, pointedAt: Bool)] {
        let started = now.addingTimeInterval(-7)
        func recording(_ change: (inout PillFace) -> Void = { _ in }) -> PillFace {
            var face = PillFace(state: .recording, levels: levels(0.8), started: started)
            change(&face)
            return face
        }
        let heard = "so the ferry leaves at seven and we should book the tickets before Friday because the last"
        let live = heard.split(separator: " ").enumerated().map { LiveWord(text: String($1), isSure: $0 < 14) }
        return [
            ("arming", PillFace(state: .arming, levels: levels(0)), false),
            ("recording, quiet", recording { $0.levels = levels(0.18) }, false),
            ("recording, loud", recording(), false),
            ("hands-free", recording { $0.handsFree = true }, false),
            ("hands-free, pointed at", recording { $0.handsFree = true; $0.actions = [.stop, .cancel] }, true),
            ("not hearing you, 3 s", recording { $0.levels = levels(0); $0.hearing = .quiet; $0.microphone = "MacBook Pro Microphone" }, false),
            ("no sound, 8 s", recording { $0.levels = levels(0); $0.hearing = .silent; $0.microphone = "MacBook Pro Microphone" }, false),
            ("no sound, long name", recording { $0.levels = levels(0); $0.hearing = .silent; $0.microphone = "Maximiliana's AirPods Pro Max (2nd generation)" }, false),
            ("no microphone left", recording { $0.levels = levels(0); $0.hearing = .silent; $0.trouble = PillWords.noneLeft }, false),
            ("one still finishing", recording { $0.finishing = 1 }, false),
            ("chosen microphone missing", recording { $0.note = "Using MacBook Pro Microphone" }, false),
            ("text selected", recording { $0.chip = PillWords.selected(12) }, false),
            ("live words", recording { $0.live = live }, false),
            ("transcribing", PillFace(state: .transcribing), false),
            ("cleaning up", PillFace(state: .cleaning), false),
            ("cleaning up, after 3 s", PillFace(state: .cleaning, note: PillWords.escAsHeard), false),
            ("cleaning up, pointed at", PillFace(state: .cleaning, note: PillWords.escAsHeard, actions: [.pasteAsHeard, .cancel]), true),
            ("pasted", PillFace(state: .ended(PillWords.pasted)), false),
            ("pasted, pointed at", PillFace(state: .ended(PillWords.pasted), actions: [.undoPaste, .whatISaid, .fix]), true),
            ("pasted as heard", PillFace(state: .ended(PillWords.pastedAsHeard)), false),
            ("copied", PillFace(state: .ended(PillWords.copiedPress)), false),
            ("learned a word", PillFace(state: .ended(PillWords.learned("Kedi"))), false),
            ("notice, short", PillFace(state: .notice(PillWords.cancelled), actions: [.undoCancel]), false),
            ("notice, pointed at", PillFace(state: .notice(PillWords.cancelled), actions: [.undoCancel]), true),
            ("notice, long", PillFace(state: .notice("Chosen microphone not found. Using MacBook Pro Microphone for this one.")), false),
            ("asking", PillFace(state: .asking(PillWords.askCancel(47)), actions: [.yes, .no]), false),
            ("error, short", PillFace(state: .problem("Didn't catch anything"), actions: [.tryAgain]), false),
            ("error, long", PillFace(state: .problem(longProblem)), false),
        ]
    }

    /// The grounds a pill has to be read on.
    static let grounds: [(name: String, color: Color, label: Color)] = [
        ("light", Color.white, Color.black.opacity(0.55)),
        ("dark", Color(red: 0.11, green: 0.11, blue: 0.12), Color.white.opacity(0.55)),
        ("page", Color(red: 0.93, green: 0.90, blue: 0.84), Color.black.opacity(0.55)),
    ]

    static func sheet(look: PillLook, size: PillSize, ground: (name: String, color: Color, label: Color)) -> some View {
        let all = faces()
        let half = (all.count + 1) / 2
        func column(_ part: ArraySlice<(name: String, face: PillFace, pointedAt: Bool)>) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(part.enumerated()), id: \.offset) { _, entry in
                    Text(entry.name).font(.system(size: 10)).foregroundStyle(ground.label).padding(.leading, PillView.margin)
                    PillView(face: entry.face, look: look, size: size, isPointedAt: entry.pointedAt)
                        .padding(.top, -8)
                }
            }
            .frame(width: 470, alignment: .topLeading)
        }
        return HStack(alignment: .top, spacing: 0) {
            column(all[..<half])
            column(all[half...])
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ground.color)
    }

    static func run(_ model: AppModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for look in PillLook.allCases {
            for size in PillSize.allCases {
                for (index, ground) in grounds.enumerated() {
                    // Dark mode only changes the system parts, such as the spinner.
                    let dark = index == 1
                    let view = AnyView(sheet(look: look, size: size, ground: ground).environment(\.colorScheme, dark ? .dark : .light))
                    let window = SelfTest.stage(view, size: NSSize(width: 960, height: size == .small ? 1_000 : 1_240), dark: dark)
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    SelfTest.capture(window, to: folder.appendingPathComponent("pill-\(look.rawValue)-\(size.rawValue)-\(ground.name).png"))
                    window.orderOut(nil)
                }
            }
        }
        await windows(model, to: folder)
        print("pill snapshots: \(folder.path)")
    }

    /// The lane's other screens: its settings, Fix Last, the quick note, the
    /// edit preview and the microphone check, light and dark.
    static func windows(_ model: AppModel, to folder: URL) async {
        let store = model.store
        let settings = model.settings
        let features = [Feature.pillMicOrder, .quickNote, .editByVoice, .pillLiveWords].map { ($0, settings.isOn($0)) }
        features.forEach { settings.setOn($0.0, true) }
        settings[.micOrder] = [
            .init(uid: "desk", name: "Desk Microphone"), .init(uid: "pods", name: PracticeData.longName + "'s AirPods"),
        ]
        _ = try? store.beginRecording(id: "pill-shot", targetApp: "Mail", audioFile: "none")
        store.update("pill-shot") {
            $0.rawText = "tell priya the green house roof is done and it cost two thousand"
            $0.cleanText = "Tell Priya the green house roof is done, and it cost two thousand."
            $0.status = .done
            $0.audioFile = nil
        }
        _ = try? store.beginRecording(id: "pill-edit", targetApp: "Notes", audioFile: "none")
        store.update("pill-edit") {
            $0.rawText = "make it a list"
            $0.cleanText = "- Book the ferry\n- Tell Priya about the roof\n- Order 14 poles"
            $0.replacedText = "Book the ferry, tell Priya about the roof, order 14 poles."
            $0.status = .done
            $0.pasted = true
            $0.audioFile = nil
        }
        store.saveQuickNote(QuickNote(id: "shot-1", createdAt: Date(timeIntervalSinceNow: -4_000), updatedAt: Date(timeIntervalSinceNow: -4_000), text: "Harborline invoice is due on Friday"))
        store.saveQuickNote(QuickNote(
            id: "shot-2", createdAt: Date(), updatedAt: Date(),
            text: "The pergola needs a second coat of paint.\nAsk Marek whether the ferry timetable changes in June, and whether \(PracticeData.longName) still wants the seventeen page seating plan."))
        defer {
            features.forEach { settings.setOn($0.0, $0.1) }
            settings.reset(.micOrder)
            store.delete("pill-shot")
            store.delete("pill-edit")
            store.quickNotes().forEach { store.deleteQuickNote($0.id) }
        }
        let book = QuickNoteBook(store: store)
        let searching = QuickNoteBook(store: store)
        searching.query = "ferry"
        let offer = VoiceEditOffer(
            id: "pill-shot", original: "Book the ferry, tell Priya about the roof, order 14 poles.", said: "make it a list",
            result: "- Book the ferry\n- Tell Priya about the roof\n- Order 14 poles")
        let results = [
            MicCheck.Result(uid: "desk", name: "Desk Microphone", accuracy: 1, clarity: 41),
            MicCheck.Result(uid: "mac", name: "MacBook Pro Microphone", accuracy: 0.94, clarity: 28),
            MicCheck.Result(uid: "pods", name: PracticeData.longName + "'s AirPods", accuracy: 0.72, clarity: 19),
        ]
        guard let item = store.item("pill-shot") else { return }
        let lesson = [Corrections.Change(heard: "green house", wanted: "greenhouse")]
        let edited = store.item("pill-edit") ?? item
        let views: [(String, NSSize, AnyView)] = [
            ("note-found", NSSize(width: 520, height: 420), AnyView(QuickNoteDetail(note: book.notes.first ?? QuickNote(id: "", createdAt: Date(), updatedAt: Date(), text: "")))),
            ("history-edit", NSSize(width: 520, height: 640), AnyView(DictationDetail(item: edited) {})),
            ("settings", NSSize(width: 700, height: 1_080), AnyView(Form { PillSection(); MicrophoneOrderSection(); SoundsSection() }.formStyle(.grouped))),
            ("fix-last", NSSize(width: 460, height: 150), AnyView(FixLastView(item: item, store: store, controller: model.controller))),
            ("fix-last-lesson", NSSize(width: 460, height: 150), AnyView(FixLastView(item: item, store: store, controller: model.controller, lessons: lesson))),
            ("quick-note", NSSize(width: 380, height: 320), AnyView(QuickNoteView(book: book))),
            ("quick-note-search", NSSize(width: 300, height: 220), AnyView(QuickNoteView(book: searching))),
            ("edit-preview", NSSize(width: 460, height: 240), AnyView(VoiceEditPreviewView(offer: offer, controller: model.controller).padding(20))),
            ("mic-check", NSSize(width: 560, height: 260), AnyView(MicCheckSheet(check: MicCheck(results: results), inputs: []))),
            ("mic-check-start", NSSize(width: 560, height: 260), AnyView(MicCheckSheet(check: MicCheck(), inputs: [.init(uid: "desk", name: "Desk Microphone")]))),
        ]
        for (name, size, view) in views {
            for dark in [false, true] {
                let look = AnyView(
                    DashboardWindow.shared.environment(view).background(Color(nsColor: .windowBackgroundColor))
                        .environment(\.colorScheme, dark ? .dark : .light))
                let window = SelfTest.stage(look, size: size, dark: dark)
                try? await Task.sleep(nanoseconds: 700_000_000)
                SelfTest.capture(window, to: folder.appendingPathComponent("pill-\(name)\(dark ? "-dark" : "").png"))
                window.orderOut(nil)
            }
        }
    }
}
