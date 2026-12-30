import Foundation

/// The notes lane's switches. Declare each as a `static let`, so code can say
/// `settings.isOn(.name)`, and list it below.
extension Feature {
    static let checkedNotes = Feature(
        id: "notes.checked", title: "Checked meeting notes",
        line: "Decisions and tasks link to the lines where they were said. Best with the bigger notes model.",
        group: .notes, isOnByDefault: false, needsDownload: true,
        measured: "With the 26B: lines right 16 of 20, was 8; tasks right 9 of 10, was 1. Far fewer lines: 12 tasks where 3.0 wrote 66 (12 test meetings, by hand). With the small model no better", opens: "settings:notesModel")
    static let wholeNotes = Feature(
        id: "notes.whole", title: "Longer lists, and days with their date",
        line: "Later lines are folded, not cut, and \u{201C}by Friday\u{201D} says which Friday.",
        group: .notes, isOnByDefault: true,
        measured: "Tasks with the right date: 6 of 9, was 0, and none wrong (5 made-up calls, measured with checked notes, which date them the same way)", opens: "meetings")
    static let todoList = Feature(
        id: "notes.todo", title: "A list of what is really to do",
        line: "Only tasks that were really taken on, with their day. The rest waits under Maybe, and what is long past under Older. Add your own, put one off, or say it is not yours.",
        group: .notes, isOnByDefault: true,
        howToTry: "Open Home and type into the field under Yours to do.", opens: "home")
    static let editNotes = Feature(
        id: "notes.edit", title: "Edit the notes",
        line: "Click a line to change it and tick tasks off. Your changes stay when the notes are written again.",
        group: .notes, isOnByDefault: true,
        howToTry: "Open a meeting, point at a line of its notes and click the pencil.", opens: "meetings")
    static let ownNotes = Feature(
        id: "notes.own", title: "My notes during a meeting",
        line: "A field beside the live transcript. What you type stays word for word.",
        group: .notes, isOnByDefault: true,
        howToTry: "Start a meeting and type beside the transcript.")
    static let meetingKinds = Feature(
        id: "notes.kinds", title: "Kinds of meeting",
        line: "One-on-one, standup, client call and class get their own sections. Needs checked meeting notes.",
        group: .notes, isOnByDefault: true,
        howToTry: "With checked notes on: the menu at the top of a meeting\u{2019}s notes.")
    static let meetingBackground = Feature(
        id: "notes.background", title: "Notes know the meeting",
        line: "The calendar, who people are and what was open last time help, and never count as said. Needs checked meeting notes.",
        group: .notes, isOnByDefault: true,
        howToTry: "With checked notes on: record the second meeting of a series and look for From last time.")
    static let notesTitle = Feature(
        id: "notes.title", title: "Titles that say what it was about",
        line: "A meeting without a title gets one from its notes. Needs checked meeting notes.",
        group: .notes, isOnByDefault: true,
        howToTry: "With checked notes on: record a meeting without giving it a title.")
    static let catchUp = Feature(
        id: "notes.catchUp", title: "Catch me up",
        line: "A button during a meeting that sums up the last ten minutes.",
        group: .notes, isOnByDefault: true,
        howToTry: "Click Catch Me Up during a meeting.")
    static let meetingPage = Feature(
        id: "notes.page", title: "A calmer meeting page",
        line: "Notes first, lines no wider than reads well, and speakers folded unless there is a question.",
        group: .notes, isOnByDefault: true,
        opens: "meetings")
    static let calmTranscript = Feature(
        id: "notes.calm", title: "The live transcript stays where you read",
        line: "Scrolling up during a meeting stops it from jumping down. New Lines goes back.",
        group: .notes, isOnByDefault: true,
        howToTry: "Scroll up in the transcript while a meeting runs.")
    static let quietStart = Feature(
        id: "notes.quiet", title: "Start recording without opening Sotto",
        line: "Saying yes to the call offer records and leaves the call in front.",
        group: .notes, isOnByDefault: true,
        howToTry: "Say yes when Sotto offers to record a call.")
    static let dictationApart = Feature(
        id: "notes.dictated", title: "Keep dictations out of the meeting",
        line: "What you dictate during a meeting is left out of its transcript and notes, with a line that brings it back.",
        group: .notes, isOnByDefault: true,
        howToTry: "Dictate into another app while a meeting runs, then look at its transcript.")

    static let notesFeatures: [Feature] = [
        todoList, wholeNotes, checkedNotes, editNotes, ownNotes, meetingKinds, meetingBackground, notesTitle, catchUp, meetingPage, calmTranscript, quietStart, dictationApart,
    ]
}

extension SettingKey where Value == String {
    /// The model that writes notes. Empty: the one that cleans up dictations.
    static let notesModel = SettingKey("notes.model", "")
}

extension SettingKey where Value == [String: String] {
    /// Only to remove it: a build before 0.4 was finished kept hashes of titles here.
    static let oldMeetingKinds = SettingKey("notes.kinds", [:])
}

/// The line on the notes that says better ones are ready.
enum NotesOffer: String, Codable {
    case open
    /// The large model was chosen, and the notes of the last two weeks could be written again.
    case recent
    /// Answered. It does not come back.
    case over
}

extension SettingKey where Value == NotesOffer {
    static let notesOffer = SettingKey("notes.offer", .open)
}

extension SettingKey where Value == NotesLength {
    static let notesLength = SettingKey("notes.length", .usual)
}

extension AppSettings {
    /// One click for both: the model, and the notes it is there for. Without the
    /// large one they go again: with the others checked notes measured no better.
    func chooseNotesModel(_ id: String, isOnDisk: (String) -> Bool = { NotesModel.isOnDisk($0) }) {
        let isLarge = NotesModel.choice(id)?.isLarge == true
        if isLarge, NotesModel.choice(self[.notesModel])?.isLarge != true, self[.notesOffer] == .open { self[.notesOffer] = .recent }
        self[.notesModel] = id
        if !isLarge { setOn(.checkedNotes, false) } else if isOnDisk(id) { setOn(.checkedNotes, true) }
    }

    /// The model that writes notes when there is room for it. Nil: the cleanup model writes them.
    func largeNotesModel(isOnDisk: (String) -> Bool = { NotesModel.isOnDisk($0) }) -> NotesModel.Choice? {
        guard isOn(.checkedNotes), let choice = NotesModel.choice(self[.notesModel]), choice.isLarge, isOnDisk(choice.id) else { return nil }
        return choice
    }

    /// Up to 4.1 a model could be chosen that never wrote, and checked notes stayed on without the large one.
    func mendNotesModel() {
        guard NotesModel.choice(self[.notesModel])?.isLarge != true else { return }
        if !self[.notesModel].isEmpty { self[.notesModel] = "" }
        if isOn(.checkedNotes) { setOn(.checkedNotes, false) }
    }

    /// The large model, when it is on this Mac and not chosen.
    var readyNotesModel: NotesModel.Choice? { readyNotesModel { NotesModel.isOnDisk($0) } }

    func readyNotesModel(_ isOnDisk: (String) -> Bool) -> NotesModel.Choice? {
        NotesModel.choice(self[.notesModel])?.isLarge == true ? nil : NotesModel.choices.first { $0.isLarge && isOnDisk($0.id) }
    }

    /// A switch the owner used. False when it stays off because something has to
    /// be chosen first: checked notes come with the large model or not at all.
    @discardableResult
    func turn(_ feature: Feature, on isOn: Bool, isOnDisk: (String) -> Bool = { NotesModel.isOnDisk($0) }) -> Bool {
        guard feature == .checkedNotes, isOn else {
            setOn(feature, isOn)
            return true
        }
        guard let large = readyNotesModel(isOnDisk) ?? NotesModel.choice(self[.notesModel]), large.isLarge, isOnDisk(large.id) else { return false }
        chooseNotesModel(large.id, isOnDisk: isOnDisk)
        return true
    }

    /// What the owner reads next to the switch, and on the way to the model.
    static let checkedNotesNeed = "Choose Gemma 4 26B as the notes model and download it (15 GB). That turns this on."
}
