import Foundation

/// From the terminal, then quits. Read-only, on the real history and
/// settings like a normal launch, and it prints numbers and names of
/// switches, never anything that was said.
///
///     Sotto --verdicts    what was kept and dropped on the What's New page
///     Sotto --trials      every trial and how it stands
///     Sotto --replay      corrected dictations and kept recordings through the present settings: totals only
@MainActor
enum ScreensCommand {
    private static let flags = ["--verdicts", "--trials", "--replay"]
    static var isRequested: Bool { CommandLine.arguments.contains(where: flags.contains) }

    static func run(model: AppModel) async -> Int32 {
        let args = CommandLine.arguments
        // From here on the history cannot be written, whatever a step would like to save.
        lock(model.store)
        if args.contains("--verdicts") { print(Review.choices(model.settings, trials: model.trials)) }
        if args.contains("--trials") { print(model.trials.report()) }
        if args.contains("--replay") { return await Replay.run(model: model) }
        return 0
    }
}

extension ScreensCommand {
    /// SQLite refuses every write on this connection from now on.
    static func lock(_ store: Store) { try? store.db.exec("PRAGMA query_only=ON") }
    static func unlock(_ store: Store) { try? store.db.exec("PRAGMA query_only=OFF") }
}

/// Corrected dictations and kept recordings again, through the steps as they
/// are set now. What the owner corrected a text to is what was wanted, so
/// the words that still differ from it say whether a change helped.
@MainActor
enum Replay {
    struct Totals: Equatable {
        var corrected = 0
        /// Heard again from the recording, not taken from what was heard then.
        var fromRecording = 0
        var words = 0
        /// Words that differ from what was wanted: as delivered, and now.
        var wrongBefore = 0
        var wrongNow = 0
        var better = 0
        var worse = 0
        /// Kept recordings nobody corrected, and how many come out differently now.
        var uncorrected = 0
        var differ = 0
    }

    /// `complete` adds what belongs to the app: its project and its profile.
    static func totals(
        _ store: Store, vault: Vault, chain: DictationChain, tools: DictationTools, canHear: Bool,
        complete: (DictationContext) -> DictationContext = { $0 }
    ) async -> Totals {
        var totals = Totals()
        // What was said in an edit by voice is an instruction, not the text.
        for item in store.items where item.status == .done && !item.unreadable && !item.rawText.isEmpty && store.runs[item.id]?.isCarriedOut != true {
            let samples = canHear ? item.audioFile.flatMap { try? AudioJournal.read(url: Paths.audioFile($0), vault: vault) } ?? [] : []
            guard item.sentText != nil || !samples.isEmpty else { continue }
            var draft = Draft(item, store.runs[item.id])
            draft.context = complete(draft.context)
            var heardAgain = false
            if !samples.isEmpty {
                var fresh = Draft(id: item.id, samples: samples)
                fresh.context = draft.context
                fresh = await chain.run(.hear, fresh, tools)
                if fresh.problem == nil, !fresh.heard.isEmpty {
                    draft = fresh
                    heardAgain = true
                }
            }
            for step in DictationChain.correcting { draft = await chain.run(step, draft, tools) }
            draft.samples = []
            guard let sent = item.sentText else {
                totals.uncorrected += 1
                if WordDiff.changed(from: item.deliveredText, to: draft.text, loose: true) > 0 { totals.differ += 1 }
                continue
            }
            let wanted = item.deliveredText
            let before = WordDiff.changed(from: sent, to: wanted, loose: true)
            let now = WordDiff.changed(from: draft.text, to: wanted, loose: true)
            totals.corrected += 1
            if heardAgain { totals.fromRecording += 1 }
            totals.words += wanted.wordCount
            totals.wrongBefore += before
            totals.wrongNow += now
            if now < before { totals.better += 1 } else if now > before { totals.worse += 1 }
        }
        return totals
    }

    static func text(_ totals: Totals) -> String {
        guard totals.corrected + totals.uncorrected > 0 else {
            return "Nothing to replay yet. Correct a dictation in History, or keep recordings under Settings, Privacy."
        }
        var lines: [String] = []
        if totals.corrected > 0 {
            lines.append("Replayed \(totals.corrected) corrected dictations (\(totals.fromRecording) from their recordings), \(totals.words) words.")
            lines.append("Words that differ from what you wanted: \(totals.wrongBefore) as delivered, \(totals.wrongNow) with the present settings.")
            lines.append("Better: \(totals.better), worse: \(totals.worse), the same: \(totals.corrected - totals.better - totals.worse).")
        }
        if totals.uncorrected > 0 {
            lines.append("Kept recordings without a correction: \(totals.uncorrected), \(totals.differ) come out differently now.")
        }
        return lines.joined(separator: "\n")
    }

    static func run(model: AppModel) async -> Int32 {
        let store = model.store
        if !store.items.isEmpty, store.items.allSatisfy(\.unreadable) {
            print("Sotto cannot read its history with the current key.")
            return 1
        }
        let hasAudio = store.items.contains { $0.status == .done && $0.audioFile != nil }
        if hasAudio {
            await model.loadSpeechModel()
            await model.syncVocabulary()
        }
        if model.settings.cleanupEnabled, model.settings.isPolishModelDownloaded(model.settings.polishModelID) { await model.loadPolishModel() }
        let tools = DictationTools(
            store: store, settings: model.settings, models: model.models, transcriber: model.transcriber, cleaner: model.cleaner)
        let totals = await totals(store, vault: model.vault, chain: model.controller.chain, tools: tools, canHear: model.models.speech == .ready,
            complete: model.controller.completeContext ?? { $0 })
        print(text(totals))
        return 0
    }
}
