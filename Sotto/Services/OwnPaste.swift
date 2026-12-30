import AppKit

/// Remembers Sotto's own last paste, for apps that do not show what is around
/// the cursor: terminals and coding agents. As long as nothing else happened
/// there, the next text goes right behind it and needs a space.
///
/// Whether something happened comes from the counters macOS keeps of key
/// presses and clicks: how many, never which. In memory only, and of the text
/// only its last character.
@MainActor
enum OwnPaste {
    struct Counts {
        var keys: UInt32 = 0
        var clicks: UInt32 = 0
        /// Seconds since the last key press.
        var sinceKey = 1_000.0
    }

    private struct Last {
        let app: pid_t
        let end: Character
        let at: Date
        var counts: Counts
    }

    private static var last: Last?
    /// The key of a dictation shortcut is down. It repeats, and those presses are Sotto's own.
    private static var isOwnKeyDown = false
    static let limit = 600.0

    /// The self test counts itself: the owner may be typing.
    static var counts: () -> Counts = system
    static let system: () -> Counts = {
        guard !AppModel.isSelfTest, !Practice.isOn else { return Counts() }
        func count(_ type: CGEventType) -> UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: type) }
        return Counts(keys: count(.keyDown), clicks: count(.leftMouseDown) &+ count(.rightMouseDown) &+ count(.otherMouseDown),
            sinceKey: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown))
    }
    static var now: () -> Date = Date.init

    private static var watch: NSObjectProtocol?

    /// Another app in front, even for a moment, ends it.
    static func start() {
        guard watch == nil, !AppModel.isSelfTest, !Practice.isOn else { return }
        watch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { appCameToFront(app) }
        }
    }

    static func appCameToFront(_ app: pid_t?) {
        if let last, last.app != app { forget() }
    }

    static func landed(_ text: String, in app: pid_t?) {
        guard let app, let end = text.last else { return forget() }
        last = Last(app: app, end: end, at: now(), counts: counts())
    }

    static func forget() { last = nil }

    // MARK: Sotto's own keys

    /// The shortcut went down. Its own press may be counted already: then it is
    /// the only one, and from just now. A single older one was another key,
    /// such as Return, whether or not macOS counts the shortcut.
    static func ownKeyDown() {
        check(allowing: counts().sinceKey < 0.15 ? 1 : 0)
        isOwnKeyDown = true
    }

    static func ownKeyUp() {
        isOwnKeyDown = false
        guard last != nil else { return }
        let now = counts()
        // Repeats of the key do not count, a click does.
        if last?.counts.clicks != now.clicks { return forget() }
        last?.counts = now
    }

    /// A shortcut that is over at once, such as the one that finishes and sends.
    static func ownKeyPressed() {
        guard !isOwnKeyDown else { return }
        ownKeyDown()
        ownKeyUp()
    }

    /// Some other key, while the shortcut is held and presses cannot be counted.
    static func otherKey() { if isOwnKeyDown { forget() } }

    private static func check(allowing own: UInt32) {
        guard let known = last?.counts, !isOwnKeyDown else { return }
        let now = counts()
        if now.clicks != known.clicks || now.keys &- known.keys > own { forget() }
    }

    // MARK: The space

    /// Whether the cursor of this app is still right behind Sotto's last text.
    static func isBehind(in app: pid_t?) -> Bool {
        if isOwnKeyDown {
            // Its release was missed, so nobody knows what was pressed since.
            isOwnKeyDown = false
            forget()
        }
        check(allowing: 0)
        guard let last, let app, last.app == app, now().timeIntervalSince(last.at) <= limit else { return false }
        return true
    }

    /// The text with a space in front, when it goes right behind the last one.
    static func continued(_ text: String, in app: pid_t?) -> String {
        guard isBehind(in: app), let last, let first = text.first else { return text }
        guard !last.end.isWhitespace, !first.isWhitespace, !".,;:!?)]}%\u{2026}\u{201D}\u{2019}\"'".contains(first) else { return text }
        return " " + text
    }

    /// Only a field that says nothing needs this. One that is empty although
    /// Sotto has just put a text there, and nobody has touched anything, says
    /// nothing either: a terminal drawn on a canvas looks like that.
    static func isNeeded(_ around: FieldReader.Around, bundleID: String?) -> Bool {
        if bundleID.map(AppKind.init) == .terminal { return true }
        guard around.kind.takesText, let before = around.before, let after = around.after else { return true }
        return before.isEmpty && after.isEmpty
    }
}
