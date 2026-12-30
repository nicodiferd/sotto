import Foundation

/// What a step may use.
@MainActor
struct DictationTools {
    let store: Store
    let settings: AppSettings
    let models: ModelStatus
    let transcriber: Transcriber
    let cleaner: Cleaner
    /// Cleans in the background and gives way to a dictation, for a look at
    /// another version. Nil for a dictation.
    var clean: ((CleanupRequest, [CleanupPart], CleanupPlan) async -> CleanupOutcome)?
    /// The trigger is held down. Nothing may be pasted then.
    var isTriggerDown: () -> Bool = { false }
    /// The user pressed Escape: nothing may be pasted any more.
    var isStopped: () -> Bool = { false }
    /// Tells the pill that the model is at work.
    var onPolishing: () -> Void = {}
    /// The owner asked for Return after this one, maybe while it was worked on.
    var wantsSend: () -> Bool = { false }
    /// Another dictation is being spoken or waits behind this one.
    var isNextWaiting: () -> Bool = { false }
    /// A busy app has taken the text after all, or not.
    var onLate: (Landing) -> Void = { _ in }
    /// Tells the pill about a word that was learned.
    var onLearned: (String) -> Void = { _ in }
}

/// The steps of a dictation, in order. `DictationController` runs them one
/// after the other and saves in between; what a step does is in its own file.
@MainActor
struct DictationChain {
    enum Name: String, CaseIterable {
        case hear, sendWords, spokenForms, directory, cleanup, fit, deliver, watch
    }

    /// From what was heard to the text that is saved.
    static let correcting: [Name] = [.sendWords, .spokenForms, .directory, .cleanup]

    typealias Step = @MainActor (Draft, DictationTools) async -> Draft

    /// The self test puts its own steps in here.
    var steps: [Name: Step] = [
        .hear: HearStep.run,
        .sendWords: SendWordsStep.run,
        .spokenForms: SpokenFormsStep.run,
        .directory: DirectoryStep.run,
        .cleanup: PersonalStep.cleanup,
        .fit: PersonalStep.fit,
        .deliver: PersonalStep.deliver,
        .watch: PersonalStep.watch,
    ]

    func run(_ name: Name, _ draft: Draft, _ tools: DictationTools) async -> Draft {
        guard let step = steps[name] else { return draft }
        let start = Date()
        var next = await step(draft, tools)
        next.run.time(name.rawValue, since: start)
        return next
    }
}
