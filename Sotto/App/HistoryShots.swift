import SwiftUI

/// History, the Directory, What's new, Tests and Quality on the practice data,
/// with their sheets and their narrowest panes, and nothing else:
/// `--selftest --history-snapshot <dir>`.
extension SelfTest {
    static func historySnapshots(_ model: AppModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = model.store
        let settings = model.settings
        let speech = model.models.speech
        model.models.speech = .ready
        let small = NSSize(width: 780, height: 520), usual = NSSize(width: 940, height: 640), large = NSSize(width: 1_500, height: 950)

        func shot(_ name: String, _ size: NSSize, dark: Bool = false, _ view: some View) async {
            let look = AnyView(view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light))
            let window = stage(look, size: size, dark: dark)
            try? await Task.sleep(nanoseconds: 900_000_000)
            capture(window, to: folder.appendingPathComponent("\(name)-\(Int(size.width))\(dark ? "-dark" : "").png"))
            window.orderOut(nil)
        }
        func tab(_ tab: DashboardTab) -> some View { DashboardWindow.shared.makeRootView(tab: tab) }
        func inApp(_ view: some View) -> some View { DashboardWindow.shared.environment(view) }
        let mine = [DashboardTab.history, .dictionary, .review, .trials, .quality]

        // Nothing yet.
        for item in mine { await shot("empty-\(item.rawValue)", usual, tab(item)) }
        await shot("empty-snippets", small, inApp(SnippetsPage()))
        await shot("empty-suggestions", NSSize(width: 560, height: 480), inApp(ProposalsSheet()))

        PracticeData.fill(model)
        for (size, dark) in [(small, false), (usual, true), (large, false)] {
            for item in mine { await shot(item.rawValue, size, dark: dark, tab(item)) }
        }
        // The pages from top to bottom.
        for item in [DashboardTab.review, .trials, .quality] {
            await shot("\(item.rawValue)-whole", NSSize(width: 780, height: 2_600), tab(item))
        }
        await shot("review-whole", NSSize(width: 940, height: 2_600), dark: true, tab(.review))
        await shot("review-open", NSSize(width: 780, height: 5_600), inApp(ReviewView(allOpen: true)))

        // A dictation at the narrowest its pane gets, plain, corrected, and with a new cleanup waiting.
        let narrow = NSSize(width: 360, height: 900)
        if let item = store.items.first { await shot("dictation", narrow, inApp(DictationDetail(item: item) {})) }
        if let item = store.item("practice-screens-3") {
            await shot("dictation-corrected", narrow, inApp(DictationDetail(item: item) {}))
            await shot("dictation-corrected", NSSize(width: 700, height: 900), dark: true, inApp(DictationDetail(item: item) {}))
            model.controller.offers[item.id] = item.rawText.prefix(1).uppercased() + item.rawText.dropFirst() + "."
            await shot("dictation-offer", narrow, inApp(DictationDetail(item: item) {}))
            model.controller.offers[item.id] = nil
            // Fixing it, and what Sotto asks afterwards.
            let sheet = NSSize(width: 560, height: 400)
            await shot("fix", sheet, inApp(CorrectionSheet(item: item)))
            await shot("fix-one", sheet, inApp(CorrectionSheet(item: item, lessons: [.init(heard: "green house", wanted: "greenhouse")])))
            await shot("fix-ordinary", sheet, inApp(CorrectionSheet(item: item, lessons: [.init(heard: "there", wanted: "their")])))
            await shot("fix-several", sheet, dark: true, inApp(CorrectionSheet(item: item, lessons: [
                .init(heard: "green house", wanted: "greenhouse"), .init(heard: "harbor line", wanted: "Harborline"), .init(heard: "there", wanted: "their"),
            ])))
        }
        // One that failed with its recording kept, and one whose recording can be played.
        _ = try? store.beginRecording(id: "shot-failed", targetApp: "Mail", audioFile: "none")
        store.update("shot-failed") {
            $0.status = .failed
            $0.error = "Transcription failed."
        }
        _ = try? store.beginRecording(id: "shot-kept", targetApp: "Notes", audioFile: "none")
        store.update("shot-kept") {
            $0.rawText = "the pergola needs a second coat of paint"
            $0.cleanText = "The pergola needs a second coat of paint."
            $0.status = .done
            $0.wordCount = 8
        }
        for id in ["shot-failed", "shot-kept"] {
            if let item = store.item(id) { await shot("dictation-\(id.dropFirst(5))", narrow, inApp(DictationDetail(item: item) {})) }
            store.delete(id)
        }
        store.items.prefix(2).forEach { PendingDelete.shared.delete($0, in: store, after: 600) }
        await shot("history-deleted", small, tab(.history))
        while PendingDelete.shared.undo() != nil {}

        // The Directory's other pages and sheets.
        await shot("snippets", small, inApp(SnippetsPage()))
        await shot("snippets", usual, dark: true, inApp(SnippetsPage()))
        await shot("snippet-editor", NSSize(width: 480, height: 420), inApp(SnippetEditor(snippet: Snippet(phrase: "review this diff", text: "Review the change below.\n\n{clipboard}"))))
        await shot("about-me", small, inApp(AboutMePage()))
        await shot("about-me", large, inApp(AboutMePage()))
        await shot("suggestions", NSSize(width: 560, height: 480), inApp(ProposalsSheet()))
        await shot("suggestions", NSSize(width: 560, height: 480), dark: true, inApp(ProposalsSheet()))
        await shot("find-my-words", NSSize(width: 680, height: 600), inApp(LearnSheet()))
        if let term = store.terms.first(where: { $0.kind == .person }) {
            await shot("edit-word", NSSize(width: 480, height: 520), inApp(TermEditor(term: term)))
        }
        model.choices.begin(BlindChoices.madeUp)
        await shot("which-is-better", NSSize(width: 680, height: 420), inApp(BlindSheet()))
        await shot("which-is-better", NSSize(width: 680, height: 420), dark: true, inApp(BlindSheet()))

        DashboardWindow.shared.navigation.tab = .home
        store.meetings.forEach { store.deleteMeeting($0.id) }
        store.items.forEach { store.delete($0.id) }
        store.deleteTerms(Set(store.terms.map(\.id)))
        settings[.trials] = []
        model.trials.madeUp = [:]
        model.models.speech = speech
        print("history snapshots: \(folder.path)")
    }
}
