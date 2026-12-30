import Foundation

/// One dictation on its way from the microphone to the cursor. Each step adds
/// its own version of the text and leaves the earlier ones alone, so a step
/// that fails or has nothing to do simply passes on what it got.
struct Draft {
    let id: String
    /// 16 kHz mono. In memory only.
    var samples: [Float] = []
    /// What was heard while it was still being spoken.
    var early: EarlyHearing?

    /// Exactly what the speech model heard. Saved as the original.
    var heard = ""
    /// After dictionary words won on the sound.
    var swapped: String?
    var swaps: [Transcriber.Swap] = []
    /// When each word of `swapped ?? heard` was said.
    var words: [WordTime] = []
    /// Without "send it" at the end, when that is a command here.
    var trimmed: String?
    /// After spoken forms ("new line", "at sign").
    var spoken: String?
    /// Parts of `spoken` that were typed out by rule ("--help", "index.ts") and
    /// have to come out of cleanup letter by letter.
    var kept: [String] = []
    /// After the Directory's own spellings.
    var fixed: String?
    var cleaned: String?
    /// Made to fit the text around the cursor. Pasted, but not saved: History
    /// shows the text on its own.
    var inserted: String?

    /// The snippets it asked for.
    var snippets: [Snippet] = []
    /// The text is a snippet, to be pasted as it is stored.
    var isExact = false
    /// The profile of the app took the period off the end.
    var lostPeriod = false
    /// What was on the clipboard, for a snippet that asks for it. Never saved.
    var clipboard: String?

    var context = DictationContext()
    /// Where cleanup was not followed. Saved beside the dictation, for History.
    var places: [KeptPlace] = []
    /// The model that wrote `cleaned`.
    var model: String?
    /// Why there is no `cleaned`, when the model was asked for it.
    var refusal: CleanupRefusal?
    /// Why nothing could be heard.
    var problem: String?
    /// It was not the recording's fault: there was no speech model to hear it with.
    var isModelMissing = false
    /// Try Again: nothing was heard the usual way.
    var isAnotherTry = false
    /// Which speech model heard it, when that was not the one in use.
    var speechModel: String?
    var pasted = false
    /// Return is pressed once the text has arrived.
    var sends = false
    /// What had the keyboard when the text was made to fit. In memory only.
    var focus: ContextReader.Focus?
    /// Where the text went. In memory only, nil when it was delivered as in 3.0.
    var landed: Landed?
    /// For an edit by voice: pasted over this selection or not at all.
    var over: OutputService.Over?
    /// An edit or a draft: what was said is an instruction, no other version of the text.
    var isEdit = false
    /// Keys of names that were on screen and of the project's words. In memory only.
    var heardRight: Set<String> = []
    /// Numbers only, saved next to the dictation.
    var run = DictationRun()

    /// The best text so far: what the next step works with, and what is saved.
    var text: String { cleaned ?? fixed ?? spoken ?? trimmed ?? swapped ?? heard }

    init(id: String, samples: [Float] = []) {
        self.id = id
        self.samples = samples
    }

    /// A dictation that was heard before, to be corrected again.
    init(_ item: Dictation, _ run: DictationRun?) {
        id = item.id
        heard = item.rawText
        swapped = item.swappedText
        context = DictationContext(item, run)
    }
}
