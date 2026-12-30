import Foundation

/// The cursor lane's switches. Declare each as a `static let`, so code can say
/// `settings.isOn(.name)`, and list it below.
extension Feature {
    /// Nobody has seen these work outside the self test. Take it out when the field lab has run on an unlocked Mac.
    private static let notInRealApps = "Untested in real apps."

    static let cursorContext = Feature(
        id: "cursor.context", title: "Look at where I am typing",
        line: "Reads the field and the window title when you press the key. Kept in memory only, never passwords.",
        group: .cursor, isOnByDefault: true)
    static let cursorNames = Feature(
        id: "cursor.names", title: "Names on screen",
        line: "Names in the window help to spell this one dictation.", group: .cursor, isOnByDefault: true,
        measured: "Names on screen heard right: 21 to 42 of 60, ordinary words changed: 0 of 426 (synthetic voices, names handed over by the test). Reading a real window: not tried yet.")
    static let cursorFit = Feature(
        id: "cursor.fit", title: "Fits the text where it goes",
        line: "Sets the space, capital and full stop to suit what is around it. In terminals only the space.",
        group: .cursor, isOnByDefault: true,
        measured: "Texts that fit their place: 53 to 103 of 103 (the table its rules were written with). " + notInRealApps)
    static let cursorLanding = Feature(
        id: "cursor.landing", title: "Checks the paste",
        line: "Says Pasted when the app took the text, and gives your clipboard back.",
        group: .cursor, isOnByDefault: true, measured: notInRealApps)
    static let cursorLearn = Feature(
        id: "cursor.learn", title: "Learns from your fixes",
        line: "Fix the same word in two dictations and Sotto learns it. Not in terminals.",
        group: .cursor, isOnByDefault: true, measured: notInRealApps)
    static let cursorSwap = Feature(
        id: "cursor.swap", title: "What I said",
        line: "Control-Option-Z swaps the pasted text for your exact words, and back. In terminals it copies them.",
        group: .cursor, isOnByDefault: true, measured: notInRealApps)
    static let cursorFinish = Feature(
        id: "cursor.finish", title: "Finish and send",
        line: "Control-Option-Return ends a dictation, pastes it and presses Return once it has arrived.", group: .cursor, isOnByDefault: true)
    static let cursorSendWords = Feature(
        id: "cursor.sendWords", title: "Say \u{201C}send it\u{201D}",
        line: "Say it at the end to press Return, in apps you choose. A sent message cannot be unsent.", group: .cursor)
    static let cursorShortcuts = Feature(
        id: "cursor.shortcuts", title: "Shortcuts win over the dictation keys",
        line: "Control-Option-V and Sotto\u{2019}s other shortcuts work, though they begin like a dictation.", group: .cursor, isOnByDefault: true)

    static let cursorFeatures: [Feature] = [
        cursorContext, cursorNames, cursorFit, cursorLanding, cursorLearn, cursorSwap, cursorFinish, cursorSendWords, cursorShortcuts,
    ]
}

/// What happens to the clipboard once a text has arrived.
enum AfterPaste: String, Codable, CaseIterable, Identifiable {
    case putBack, keepDictation
    var id: String { rawValue }
    var title: String {
        switch self {
        case .putBack: return "Put back what I had copied"
        case .keepDictation: return "Leave the dictation on it"
        }
    }
}

extension SettingKey where Value == AfterPaste {
    static let afterPaste = SettingKey("cursor.afterPaste", .putBack)
}

extension SettingKey where Value == [String] {
    /// Bundle ids of apps Sotto never looks into. Password managers from the start.
    static let neverReadApps = SettingKey("cursor.neverReadApps", [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.dashlane.dashlanephonefinal", "com.dashlane.Dashlane", "com.lastpass.LastPass", "com.lastpass.lastpassmacdesktop",
        "org.keepassxc.keepassxc", "com.keepassium.mac", "com.markmcguill.strongbox.mac", "com.nordpass.macos.NordPass", "me.proton.pass.electron",
        "com.enpass.Enpass", "in.sinew.Enpass-Desktop",
    ])
    /// Bundle ids of apps where "send it" at the end presses Return.
    static let sendWordsApps = SettingKey("cursor.sendWordsApps", [])
}
