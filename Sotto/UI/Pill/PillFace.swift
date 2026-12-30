import Foundation

/// Everything the pill shows at one moment, as a plain value. The view draws
/// it and knows nothing else, so every state can be rendered without a
/// microphone, and a test can say what the owner would see.
struct PillFace: Equatable {
    enum State: Equatable {
        case hidden
        /// The microphone is opening and has not delivered a sample yet.
        case arming
        case recording
        case transcribing
        case cleaning
        /// How a dictation ended: "Pasted", "Pasted as heard", "Copied".
        case ended(String)
        case notice(String)
        /// Something went wrong.
        case problem(String)
        /// A question with a yes and a no, such as cancelling a long recording.
        case asking(String)
    }

    typealias Hearing = SoundWatch.Hearing

    var state: State = .hidden
    /// 0...1, oldest first.
    var levels: [Float] = []
    /// When the clock started. Nil while arming.
    var started: Date?
    var handsFree = false
    /// Dictations spoken before this one that are still being finished.
    var finishing = 0
    var hearing: Hearing = .fine
    var microphone: String?
    /// Nothing is being recorded right now, and why. Takes the place of the microphone's name.
    var trouble: String?
    /// A second, smaller line: a key to press, or what to know.
    var note: String?
    /// What the dictation will act on, such as "12 words selected".
    var chip: String?
    /// The words heard so far.
    var live: [LiveWord] = []
    /// What can be clicked when the mouse is over the pill.
    var actions: [PillAction] = []
    /// The words of 3.0: "Polishing".
    var oldWords = false

    var isHidden: Bool { state == .hidden }

    /// Everything that changes how large the pill is. Levels and the clock do not.
    var shape: String {
        "\(state)|\(hearing)|\(handsFree)|\(finishing)|\(microphone ?? "")|\(trouble ?? "")|\(note ?? "")|\(chip ?? "")|\(live.isEmpty)|\(actions)"
    }

    /// The face as it is drawn while these buttons show: a hint that says
    /// what the button beside it says is left out.
    func drawn(with buttons: [PillAction]) -> PillFace {
        guard note == PillWords.escAsHeard, buttons.contains(.pasteAsHeard) else { return self }
        var face = self
        face.note = nil
        return face
    }

    /// The smaller line under "No sound from the microphone".
    var underSilence: String? { trouble ?? microphone }

    /// What VoiceOver reads for the pill, and what it announces when it changes.
    var spoken: String {
        var parts: [String] = []
        switch state {
        case .hidden: return ""
        case .arming: parts.append("Getting the microphone")
        case .recording:
            switch hearing {
            case _ where trouble != nil: parts.append(trouble ?? "")
            case .fine: parts.append(handsFree ? "Recording hands-free. Tap the shortcut to finish." : "Recording")
            case .quiet, .silent: parts.append("Not hearing you" + (microphone.map { " on \($0)" } ?? ""))
            }
            if finishing > 0 { parts.append(finishing == 1 ? "One dictation is still finishing" : "\(finishing) dictations are still finishing") }
        case .transcribing: parts.append("Transcribing")
        case .cleaning: parts.append(oldWords ? "Polishing" : "Cleaning up")
        case .ended(let text), .notice(let text), .problem(let text), .asking(let text): parts.append(text)
        }
        if let chip { parts.append(chip) }
        if let note { parts.append(PillWords.spokenKeys(note)) }
        return parts.joined(separator: ". ")
    }
}

/// One word of the live text. Words that may still change are shown dimmer.
struct LiveWord: Equatable {
    var text: String
    var isSure: Bool
}

/// A button on the pill.
enum PillAction: String, Equatable, CaseIterable {
    case stop, cancel, pasteAsHeard, undoCancel, undoPaste, whatISaid, fix, yes, no, tryAgain

    var title: String {
        switch self {
        case .stop: return "Finish"
        case .cancel: return "Cancel"
        case .pasteAsHeard: return "Paste as heard"
        case .undoCancel, .undoPaste: return "Undo"
        case .whatISaid: return "What I said"
        case .fix: return "Fix"
        case .yes: return "Cancel it"
        case .no: return "Keep going"
        case .tryAgain: return "Try again"
        }
    }

    /// A symbol for the ones that are clear without a word.
    var symbol: String? {
        switch self {
        case .stop: return "stop.fill"
        case .cancel: return "xmark"
        default: return nil
        }
    }

    var help: String {
        switch self {
        case .stop: return "Finish and paste"
        case .cancel: return "Cancel this dictation"
        case .pasteAsHeard: return "Skip cleanup and paste what was heard"
        case .undoCancel: return "Paste the cancelled dictation"
        case .undoPaste: return "Remove the pasted text"
        case .whatISaid: return "Swap in exactly what was heard"
        case .fix: return "Fix the last dictation"
        case .yes: return "Cancel this recording"
        case .no: return "Go on recording"
        case .tryAgain: return "Listen to the recording again"
        }
    }
}

/// The few words the pill uses, in one place.
enum PillWords {
    static let pasted = "Pasted"
    static let pastedAsHeard = "Pasted as heard"
    static let copied = "Copied"
    static let copiedPress = "Copied. Press ⌘V"
    static let escAsHeard = "Esc: paste as heard"
    static let cancelled = "Cancelled"
    static let tooShort = "Too short. Hold the key while you talk"
    static let wasOpening = "The microphone was still opening. Say it again"
    static let waitsForModel = "Saved. It is written out once the speech model is there"
    static let pastedElsewhere = "Pasted where the cursor is, not sent"
    static let holdOrTapTwice = "Hold to talk, or tap twice"
    static let didNotCatch = "Didn't catch anything"
    static let stillThere = "Still dictating?"
    static let reconnecting = "Microphone lost. Reconnecting"
    static let noneLeft = "No other microphone. Nothing is recorded"
    static let cutOff = "The microphone stopped before the end. Check the last words"
    static let cutOffEarlier = "In an earlier dictation the microphone stopped before the end"
    static let tooQuiet = "Heard no sound"
    static let stillLoading = "Loading the speech model. Keep talking"

    static func notHearing(_ microphone: String?) -> String { "Not hearing you" }
    static func noSound(_ microphone: String?) -> String {
        guard let microphone, !microphone.isEmpty else { return "No sound from the microphone" }
        return "No sound from \(microphone)"
    }

    static let tooMuchSelected = "Too much selected for an edit by voice"
    /// The key was held, and nothing arrived.
    static func nothingArrived(_ microphone: String?) -> String {
        "No sound came from \(microphone.flatMap { $0.isEmpty ? nil : $0 } ?? "the microphone"). Nothing was recorded"
    }

    static func selected(_ words: Int) -> String { words == 1 ? "1 word selected" : "\(words) words selected" }
    static func finishing(_ count: Int) -> String { "\(count) finishing" }
    static func learned(_ word: String) -> String { "Learned \(word)" }
    static func askCancel(_ seconds: Int) -> String { "Cancel \(clock(seconds))?" }

    static func clock(_ seconds: Int) -> String { "\(seconds / 60):" + String(format: "%02d", seconds % 60) }

    /// Key symbols as words, for VoiceOver.
    static func spokenKeys(_ text: String) -> String {
        text.replacingOccurrences(of: "⌘V", with: "Command V").replacingOccurrences(of: "Esc:", with: "Escape:")
            .replacingOccurrences(of: "⌃⌥", with: "Control Option")
    }

    /// How a delivered dictation ended, in the pill's words. "As heard" only
    /// when cleanup was wanted and did not happen: with cleanup off, or for
    /// two words, nobody expects it.
    static func ending(pasted: Bool, wantedPaste: Bool, cleanup: String?, cleanupWanted: Bool) -> String {
        guard pasted else { return wantedPaste ? copiedPress : copied }
        guard cleanupWanted, let cleanup else { return self.pasted }
        // Named one by one: a snippet, an edit and a sentence with nothing to fix are not "as heard".
        let failed = [DictationRun.Cleanup.notReady, .unsaid].map(\.rawValue).contains(cleanup) || cleanup == DictationRun.skippedCleanup
            || CleanupRefusal(rawValue: cleanup) != nil
        return failed ? pastedAsHeard : self.pasted
    }
}

/// What the dictation controller tells the pill beyond its phase.
struct PillSignals: Equatable {
    enum Tone: Equatable { case plain, problem }
    /// A question the pill asks while recording.
    enum Asking: Equatable {
        /// Escape on a recording this many seconds long.
        case cancel(Int)
        /// A hands-free recording that has heard nothing for a long time.
        case stillThere
    }

    /// When the recording in progress began.
    var pressedAt: Date?
    /// Whether samples are coming, and a voice in them.
    var sound = SoundWatch()
    var microphone: String?
    /// Said under the recording: a missing microphone, a model still loading.
    var note: String?
    /// Dictations in line that the pill is not showing as its main state.
    var finishing = 0
    /// Of the message that is showing.
    var tone: Tone = .plain
    var actions: [PillAction] = []
    var asking: Asking?
    /// Since when cleanup has been running on the text that shows, while that
    /// text can be pasted as heard instead. Nil for an edit, a draft, or work
    /// from History: there is nothing to paste.
    var asHeardSince: Date?
    /// Words in the selection the dictation will act on.
    var selectedWords: Int?
    var live: [LiveWord] = []
}
