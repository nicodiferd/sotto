import Foundation

/// The screens lane's switches. Declare each as a `static let`, so code can say
/// `settings.isOn(.name)`, and list it below.
extension Feature {
    static let trials = Feature(
        id: "screens.trials", title: "Tests",
        line: "Tries two ways of a small thing in turn and says which did better. None starts by itself.",
        group: .screens, isOnByDefault: true,
        measured: "The same thing on both sides, 3,000 made-up trials: a winner named in 5% by dictation and 4% by day, ended early by a guard in 1% by dictation and in none by day.",
        howToTry: "Open Tests and press Start on one.", opens: "trials")
    static let blindChoice = Feature(
        id: "screens.blind", title: "Which is better?",
        line: "Shows a dictation cleaned up two ways, unlabelled, and counts which you pick.",
        group: .screens, isOnByDefault: true,
        measured: "No real preference: a winner named in 2.6% of 3,000 made-up tries. A true 70 to 30 is found by 47 choices in 56%, by 85 in 92%.",
        howToTry: "Open it and press 1, 2 or 0 ten times.", opens: "choices")
    static let quality = Feature(
        id: "screens.quality", title: "Quality page",
        line: "How dictations went, as far as Sotto could check: kept or edited, words fixed, speed, cleanup skipped.",
        group: .screens, isOnByDefault: true, howToTry: "Open it. It says so when there is too little to tell.", opens: "quality")
    static let newHome = Feature(
        id: "screens.home", title: "Home you can act on",
        line: "The Home of 4.0: the last three dictations, your tasks and your meeting. Shown when Quiet Home is off.",
        group: .screens, isOnByDefault: true,
        measured: "Things to act on above the fold at 780 x 520: 7, was 0.", howToTry: "Open Home.", opens: "home")
    static let quietHome = Feature(
        id: "screens.quietHome", title: "Quiet Home",
        line: "One line that says Sotto is ready, the last thing you said, and what is yours to do.",
        group: .screens, isOnByDefault: true, howToTry: "Open Home.", opens: "home")
    static let homeNumbers = Feature(
        id: "screens.homeNumbers", title: "Numbers on Home",
        line: "Words dictated, dictations, time speaking and time saved, and a bar for each of the last 14 days.",
        group: .screens, isOnByDefault: true, howToTry: "Open Home. Point at a bar for the day and its words.", opens: "home")
    static let shortSidebar = Feature(
        id: "screens.sidebar", title: "Six pages in the sidebar",
        line: "What\u{2019}s new, Tests and Quality move to Settings, About.",
        group: .screens, isOnByDefault: true, howToTry: "Open Settings, then About.", opens: "settings:about")
    static let fastHistory = Feature(
        id: "screens.history", title: "Faster History",
        line: "Opens on the newest, with day headings, Return to paste, Command-C, Command-E, and Delete with undo.",
        group: .screens, isOnByDefault: true,
        measured: "Copy the last dictation: 1 key after opening, was 2 clicks.", howToTry: "Open History and press Command-C.", opens: "history")
    static let threeTexts = Feature(
        id: "screens.threeTexts", title: "A correction keeps what was delivered",
        line: "Heard, delivered and corrected are three texts, with what changed word by word.",
        group: .screens, isOnByDefault: true,
        howToTry: "Fix a dictation in History, then open What changed.", opens: "history")
    static let compareCleanup = Feature(
        id: "screens.compare", title: "Clean up another way",
        line: "Cleans a dictation again in the other style and shows both before anything is replaced.",
        group: .screens, isOnByDefault: true, howToTry: "In History, open More below a dictation and choose Try Rewrite or Try Tidy.", opens: "history")
    static let unsureWords = Feature(
        id: "screens.unsure", title: "Shows the words it was not sure of",
        line: "In History, a word the speech model doubted has a dotted line. Click it for what the Directory would say.",
        group: .screens, isOnByDefault: true, howToTry: "Open a dictation in History and look at Heard.", opens: "history")
    static let playAudio = Feature(
        id: "screens.play", title: "Play a kept recording",
        line: "A play button on dictations whose recording is kept. It is decrypted in memory only.",
        group: .screens, isOnByDefault: true,
        howToTry: "Keep recordings for 7 days under Settings, Privacy, dictate, then press Play in History.", opens: "settings:keep")
    static let settingsGroups = Feature(
        id: "screens.settings", title: "Settings in groups",
        line: "\(SettingsGroup.allCases.count == 9 ? "Nine" : "\(SettingsGroup.allCases.count)") groups, a search field and short help, where one long page was.",
        group: .screens, isOnByDefault: true,
        measured: "Longest group 696 pt, was one page of 2,622. Help text of the 3.0 settings 148 words, was 508.", howToTry: "Open Settings and type \u{201C}sound\u{201D}.",
        opens: "settings")
    static let menus = Feature(
        id: "screens.keys", title: "Keys and menus",
        line: "Command-1 to 6, Command-comma, Command-N, Command-E and Command-F, in a real menu bar.",
        group: .screens, isOnByDefault: true,
        measured: "11 keys in the menu bar, was one hidden key.", howToTry: "With the window in front, press Command-4, then Command-F.")
    static let strongColors = Feature(
        id: "screens.colors", title: "Text you can read",
        line: "Times, warnings and captions are dark enough, in light and in dark.",
        group: .screens, isOnByDefault: true,
        measured: "Faintest text in Sotto\u{2019}s own colours 4.9 to 1, was 1.9 to 1 (measured from renders, the bar is 4.5).",
        howToTry: "Open a meeting and look at the times beside the lines.", opens: "meetings")
    static let quietBackups = Feature(
        id: "screens.backups", title: "Backups in the background",
        line: "A backup no longer holds up the window, and a restore keeps recordings that failed after it.",
        group: .screens, isOnByDefault: true, howToTry: "Press Back Up Now under Settings, Privacy, while you scroll.", opens: "settings:backups")

    static let screensFeatures: [Feature] = [
        trials, blindChoice, quality, newHome, quietHome, homeNumbers, shortSidebar, fastHistory, threeTexts, compareCleanup, unsureWords, playAudio, settingsGroups, menus,
        strongColors, quietBackups,
    ]
}

extension SettingKey where Value == Bool {
    /// The sound when a recording begins. The one at the end stays.
    static let startSound = SettingKey("screens.startSound", true)
}

/// How long a recording runs on after the key lifts, as in 3.0.
enum Tail { static let seconds = 0.2 }

extension SettingKey where Value == String {
    /// The version whose What's New page was shown.
    static let reviewShown = SettingKey("screens.reviewShown", "")
    /// See `KeepRecordings`.
    static let keepRecordings = SettingKey("screens.keepRecordings", KeepRecordings.no.rawValue)
}

extension SettingKey where Value == [String] {
    /// Every version whose What's new page opened by itself. A list, because
    /// 4.0 writes its own number over a single one each time it is opened.
    static let reviewsShown = SettingKey("screens.reviewsShown", [])
}

/// Recordings of dictations, beyond the text. Off as in 3.0.
enum KeepRecordings: String, CaseIterable, Identifiable {
    case no, week, corrected
    var id: String { rawValue }
    var title: String {
        switch self {
        case .no: return "No"
        case .week: return "7 days, corrected ones 90 days"
        case .corrected: return "1 day, corrected ones 90 days"
        }
    }

    /// Days a finished dictation's recording stays.
    func days(corrected: Bool) -> Double {
        switch self {
        case .no: return 0
        // What the owner corrected is what a replay learns from: 90 days with either choice.
        case .week: return corrected ? 90 : 7
        // A day to correct it in.
        case .corrected: return corrected ? 90 : 1
        }
    }
}

// MARK: Trials

extension Trial {
    /// A switch as a trial: A is off, as in 3.0, and B is on.
    static func of(
        _ feature: Feature, id: String, title: String, a: String = "Off", b: String = "On", unit: Unit, notice: String, caution: String? = nil,
        idle: @escaping @MainActor @Sendable (AppSettings) -> String? = { _ in nil },
        counts: @escaping @MainActor @Sendable (Dictation, DictationRun) -> Bool = { _, _ in true }
    ) -> Trial {
        Trial(
            id: id, title: title, a: a, b: b, unit: unit, notice: notice, caution: caution, feature: feature, setting: feature.setting,
            current: { $0.isOn(feature) ? .b : .a }, choose: { $0.setOn(feature, $1 == .b) }, idle: idle, counts: counts)
    }

    static let startSound = Trial(
        id: "sound", title: "Start sound", a: "With the sound", b: "Silent", unit: .day,
        notice: "On some days a dictation starts without its sound.", setting: SettingKey<Bool>.startSound.stored,
        current: { $0[.startSound] ? .a : .b }, choose: { $0[.startSound] = $1 == .a },
        idle: { settings in
            guard settings.playSounds else { return "Sounds are off." }
            let isSilent = settings.isOn(.pillSounds) && (settings[.soundSet] == .none || settings[.soundVolume] <= 0)
            return isSilent ? "The sounds are set to silent." : nil
        })
    static let liveWords = Trial.of(
        .pillLiveWords, id: "words", title: "Words while you talk", a: "Without", b: "With the words", unit: .day,
        notice: "On some days the words appear above the pill while you talk.",
        caution: "On some days no words appear above the pill.",
        idle: { _ in LiveWords.isMacHot() ? "The Mac is hot or saving power, so no words are shown." : nil },
        // The first words come after two seconds.
        counts: { item, _ in item.duration >= 3 })
    static let cleanupPrompt = Trial.of(
        .cleanupPrompt, id: "prompt", title: "Cleanup", a: "Old cleanup", b: "New cleanup", unit: .dictation,
        notice: "Every other dictation is cleaned up with the prompt of 3.0. The other checks of 4.0 stay.",
        caution: "Half of your dictations get the old cleanup, which needed more fixes.",
        idle: { $0.cleanupEnabled ? nil : "Cleanup is off." },
        // Without the model there is no prompt.
        counts: { DictationRun.asksCleanup($1.cleanup) })

    /// Every trial that is ready to start. Not among them, because these numbers
    /// could never tell: where the pill sits and when it appears (a matter of
    /// taste, under Settings, Pill), and a shorter wait after the release (a
    /// clipped word looks like any other text).
    static let all: [Trial] = [startSound, liveWords, cleanupPrompt]

    /// What starts by itself: nothing. A test begins with a click on the Tests page.
    static let first: [Trial] = []
}
