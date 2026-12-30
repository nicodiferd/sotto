import Foundation

/// Where a dictation is going, as far as it could be read in time. Everything
/// is optional. It stays in memory, is dropped with the dictation, and is
/// never logged: the texts are whatever was on the owner's screen.
struct DictationContext: Equatable, Sendable {
    var appName: String?
    var bundleID: String?
    var windowTitle: String?
    var appKind: AppKind?
    /// What the website is for, for a dictation of earlier: its address is gone by then.
    var siteKind: AppKind?
    /// The process that was in front, to notice when it is another one later.
    var processID: Int32?
    /// The app whose window has the keyboard. Another one than in front while
    /// a panel such as Spotlight or Fix Last is open. Nil when nobody knows.
    var keyboardID: Int32?
    /// The path or address of what is open in the window, when the app tells.
    var document: String?
    /// What has the keyboard: a text field, surely none, or nobody knows.
    var field: FieldKind?
    /// The field's text on both sides of the cursor.
    var before: String?
    var after: String?
    var selection: String?
    /// Where that selection is. There also when it is too long to be read.
    var selected: Selected?
    /// The field that had the keyboard, to know later whether it still has it.
    var place: FieldPlace?
    /// Names that were seen near the cursor or in the window.
    var names: [String]?
    /// Places that sounded like a Directory word and were decided to be none.
    var notMeant: [Transcriber.Swap] = []
    /// The project being worked on.
    var project: String?
    /// Names of that project, and how they are said (see `ProjectWords`).
    var projectWords: ProjectWords?
    /// How texts are treated in this app, decided at key down.
    var profile: AppProfile?

    /// Cleaned in this style, whatever the app or the settings say. For a look at another version.
    var style: AppSettings.CleanupStyle?
    /// Which way counts, in the trials that run.
    var sides: Trial.Sides = [:]

    /// Takes out everything that was on screen. Called once the text is delivered.
    mutating func forgetScreen() {
        (windowTitle, document, before, after, selection, names) = (nil, nil, nil, nil, nil, nil)
        selected = nil
        notMeant = []
        place = nil
        projectWords = nil
    }
}

/// A selection in a field of another app, to find out later whether it is still there. In UTF-16 units.
struct Selected: Equatable, @unchecked Sendable {
    var node: FieldNode?
    var start: Int
    var length: Int

    static func == (a: Selected, b: Selected) -> Bool {
        guard a.start == b.start, a.length == b.length else { return false }
        guard let one = a.node, let other = b.node else { return a.node == nil && b.node == nil }
        return one.isSame(as: other)
    }
}

/// Which field had the keyboard. In memory only.
struct FieldPlace: Equatable, @unchecked Sendable {
    var node: FieldNode?
    /// What the field is called. Many chats have one field for all of them, and only its name says who gets the message.
    var label: String?
    /// Sotto may not look into the app, or an app keeps what is typed to
    /// itself: then only the window is known, by the number macOS gives it.
    var isBlind = false
    /// Sotto may look, and the app answered that nothing in it has the keyboard:
    /// a terminal that draws everything itself. When it says the same later,
    /// there is nothing to compare but the window either.
    var hasNoField = false
    var window: Int?

    /// `unknown` when either of the two could not be seen.
    enum Match { case same, other, unknown }

    func match(_ now: FieldPlace) -> Match {
        // As in 4.1 it is the app that counts then, and the window when macOS tells which.
        if isBlind { return window == nil || now.window == nil || window == now.window ? .same : .other }
        if hasNoField, now.hasNoField { return FieldPlace(isBlind: true, window: window).match(now) }
        guard let node, let other = now.node else { return .unknown }
        guard node.isSame(as: other) else { return .other }
        guard let label, let new = now.label else { return .same }
        return label == new ? .same : .other
    }

    /// Titles change by themselves: a count of new messages, a mark for unsaved work, something that turns.
    /// Another place is only one where each has a word the other does not have.
    static func isAnotherTitle(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        func words(_ title: String) -> Set<String> { Set(title.lowercased().split { !$0.isLetter }.map(String.init)) }
        let (one, other) = (words(a), words(b))
        return !one.isSubset(of: other) && !other.isSubset(of: one)
    }

    static func == (a: FieldPlace, b: FieldPlace) -> Bool {
        guard a.label == b.label, a.isBlind == b.isBlind, a.hasNoField == b.hasNoField, a.window == b.window else { return false }
        guard let one = a.node, let other = b.node else { return a.node == nil && b.node == nil }
        return one.isSame(as: other)
    }
}

/// What the keyboard goes to.
enum FieldKind: Equatable, Sendable {
    case text
    /// A field for finding something: no full stop at the end.
    case search
    /// Never read, never pasted into.
    case secure
    /// Surely no place for text, such as a button or a list in the Finder.
    case notText
    /// The app does not say.
    case unknown

    var takesText: Bool { self == .text || self == .search }
}

extension DictationContext {
    /// Where an earlier dictation went, as far as that was saved. What was on
    /// screen then is gone, and what is in front now is somewhere else.
    init(_ item: Dictation, _ run: DictationRun?) {
        self.init(appName: item.targetApp, appKind: run?.appKind.flatMap(AppKind.init), siteKind: run?.siteKind.flatMap(AppKind.init))
    }

    /// Nobody is typing there any more: no names, no project of the moment.
    var isPast: Bool { bundleID == nil }
}

/// What an app is for, from its bundle id alone. A terminal inside another app
/// (Orca, VS Code) is recognized by its field, see `FieldReader.isTerminal`.
enum AppKind: String, Codable, CaseIterable, Sendable {
    case assistant, code, terminal, chat, mail, notes, browser, other

    init(bundleID: String) {
        let id = bundleID.lowercased()
        self = Self.known.first { entry in entry.ids.contains { id == $0 || id.hasPrefix($0 + ".") } }?.kind ?? .other
    }

    private static let known: [(kind: AppKind, ids: [String])] = [
        (.assistant, ["com.anthropic.claudefordesktop", "com.openai.chat", "com.openai.codex", "ai.perplexity.mac"]),
        // Orca and Conductor run coding agents. 230313mzl4w4u92 is Cursor.
        (.code, [
            "com.stablyai.orca", "com.conductor.app", "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium", "com.apple.dt.xcode",
            "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.google.antigravity", "dev.kiro.desktop", "com.trae.app",
            "dev.zed.zed", "dev.zed.zed-preview", "com.jetbrains", "com.google.android.studio", "com.sublimetext.4", "com.sublimetext.3", "com.panic.nova",
        ]),
        (.terminal, [
            "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.warp-stable", "dev.warp.warp-preview",
            "net.kovidgoyal.kitty", "com.github.wez.wezterm", "org.alacritty", "io.alacritty", "co.zeit.hyper", "org.tabby", "com.cmuxterm.app",
        ]),
        (.chat, ["com.tinyspeck.slackmacgap", "com.hnc.discord", "com.apple.mobilesms", "com.microsoft.teams2", "net.whatsapp.whatsapp", "ru.keepcoder.telegram"]),
        (.mail, ["com.apple.mail", "com.microsoft.outlook", "com.readdle.smartemail-mac"]),
        (.notes, ["com.apple.notes", "md.obsidian", "notion.id", "net.shinyfrog.bear", "com.apple.textedit"]),
        (.browser, ["com.apple.safari", "com.google.chrome", "org.mozilla.firefox", "company.thebrowser", "com.microsoft.edgemac", "com.brave.browser"]),
    ]
}
