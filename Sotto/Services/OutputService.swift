import AppKit
import ApplicationServices

/// Puts finished text on the clipboard and, when allowed, pastes it into the
/// app the user is typing in.
@MainActor
enum OutputService {
    /// Where text goes. The self test puts its own in here and never pastes.
    struct Outlet {
        var canPaste: () -> Bool
        var copy: (String) -> Void
        var paste: () -> Bool
        /// Without these, texts are delivered the way 3.0 did.
        var landing: LandingOutlet?
        /// Goes up whenever somebody copies something.
        var changeCount: () -> Int = { NSPasteboard.general.changeCount }
    }

    /// What it takes to know whether a text arrived.
    struct LandingOutlet {
        var clipboard: NSPasteboard
        /// The process in front.
        var front: () -> pid_t?
        /// What has the keyboard in it.
        var focus: (pid_t, String?) async -> ContextReader.Focus
        var press: (Keys.Press) -> Bool
        /// macOS lets Sotto type into this app.
        var mayControl: (String?) -> Bool = { _ in true }
        /// Whether the app answers at all right now.
        var isAnswering: (pid_t) async -> Bool = { _ in true }
        /// What has the keyboard, without asking anything about it.
        var focused: ((pid_t) async -> FieldNode?)?
        /// The app whose window has the keyboard while this one is in front, nil when nobody knows.
        var keyboard: (pid_t) async -> pid_t? = { _ in nil }
        /// The app's window in front, by its number. Nil when nobody knows.
        var window: (pid_t) async -> Int? = { _ in nil }
        /// The app in front is the one a text is meant for, maybe started again or another part of it.
        var isSameApp: (pid_t, Target) -> Bool = { $0 == $1.processID }
    }

    static let system = Outlet(
        canPaste: { !Practice.isOn && AXIsProcessTrusted() },
        copy: {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString($0, forType: .string)
        },
        paste: sendPasteKeystroke,
        landing: LandingOutlet(
            clipboard: .general, front: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            focus: { await ContextReader.focus($0, bundleID: $1) }, press: Keys.send, mayControl: Keys.mayControl,
            isAnswering: { pid in await ContextReader.offMain { ContextReader.isAnswering(pid) } },
            focused: { pid in await ContextReader.offMain { ContextReader.focusedField(in: pid) } },
            keyboard: { front in
                if let own = ContextReader.ownKeyboard { return own }
                let focused = await ContextReader.offMain { ContextReader.keyboard(AXNode.focusedAnywhere?.processID, front: front) }
                // A panel of Sotto's own may have opened meanwhile.
                return ContextReader.ownKeyboard ?? focused
            },
            window: { pid in await ContextReader.offMain { ContextReader.frontWindow(of: pid) } },
            isSameApp: { front, target in
                guard front != target.processID, let id = target.bundleID, let now = AppFace(front) else { return true }
                return now.isSameApp(as: AppFace(processID: target.processID ?? 0, bundleID: id))
            }))
    static var outlet = system

    static var canPaste: Bool { outlet.canPaste() }
    static func copy(_ text: String) { outlet.copy(text) }

    private static var lastPaste = Date.distantPast
    /// The app in front reads the clipboard a moment after the keystroke. A
    /// second text that came sooner would be pasted twice, and the first not at all.
    private static let gap = 0.3

    /// A text that was only copied while the owner was already dictating the
    /// next one, so there was no chance to paste it yet.
    private static var unseen: (text: String, isStillThere: () -> Bool)?

    /// The text, behind the one that would be lost from the clipboard by it.
    private static func joined(_ text: String) -> String {
        defer { unseen = nil }
        guard let unseen, unseen.isStillThere() else { return text }
        return unseen.text + "\n" + text
    }

    /// Copies the text, then pastes it if `autoPaste` is on and macOS has
    /// granted Accessibility access. Returns true when a paste was sent.
    ///
    /// While `isHeld` says the trigger is down, the paste waits: the keys held
    /// would turn it into another shortcut. Once `isStopped`, nothing is
    /// copied or pasted any more.
    @discardableResult
    static func deliver(
        _ text: String, autoPaste: Bool, isHeld: () -> Bool = { false }, isStopped: () -> Bool = { false },
        isNextWaiting: () -> Bool = { false }
    ) async -> Bool {
        guard !isStopped() else { return false }
        guard autoPaste, canPaste else {
            let whole = joined(text)
            copy(whole)
            let count = outlet.changeCount()
            if isNextWaiting() { unseen = (whole, { outlet.changeCount() == count }) }
            return false
        }
        unseen = nil
        repeat {
            while isHeld() || Date().timeIntervalSince(lastPaste) < gap {
                guard !isStopped() else { return false }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            guard !isStopped() else { return false }
            copy(text)
            // Give the pasteboard a moment to settle before the keystroke lands.
            try? await Task.sleep(nanoseconds: 80_000_000)
        } while isHeld()
        guard !isStopped() else { return false }
        lastPaste = Date()
        return outlet.paste()
    }

    // MARK: Knowing whether it arrived

    /// The last text that was put on the clipboard for a paste, until the clipboard is given back.
    private static var pending: PasteTransaction?

    /// How long an app may take to read the text before Sotto says that it did not.
    static var patience = 1.2
    /// And how long after that it is still noticed.
    static var lateLimit = 8.0
    /// The app was busy when it got the last keystroke, and has not read the text yet.
    private static var open: (transaction: PasteTransaction, app: pid_t?, until: Date)?

    /// The app a text belongs to.
    struct Target {
        var processID: pid_t?
        var bundleID: String?
        /// The app whose window had the keyboard at key down, when that is known.
        var keyboardID: pid_t?
        /// The owner may have put the app on the list of those never looked into.
        var mayRead = true
        /// The field at key down, and the title of its window. Return is only pressed there.
        var field: FieldPlace?
        var title: String?

        private var kind: AppKind { bundleID.map(AppKind.init) ?? .other }
        /// Where one field serves several people, only its name says who gets the
        /// message. An agent has a field of its own, and its name may be a hint
        /// that changes once the agent is done.
        var comparesName: Bool { ![.code, .assistant, .terminal].contains(kind) }
        /// The same for the title: a terminal or an editor is renamed after what goes on in it.
        var comparesTitle: Bool { ![.code, .terminal].contains(kind) }
    }

    /// A selection that a text replaces, and nothing else than that.
    struct Over {
        var node: FieldNode?
        /// In UTF-16 units, as it was at key down.
        var start: Int
        var length: Int
        /// As `FieldReader.clean` gives it.
        var text: String

        init(node: FieldNode?, start: Int, length: Int, text: String) {
            (self.node, self.start, self.length, self.text) = (node, start, length, text)
        }

        /// What is selected there now. Nil when that is not known in full.
        init?(_ focus: ContextReader.Focus) {
            guard let node = focus.node, let start = focus.around.start, let length = focus.around.selected, let text = focus.around.selection
            else { return nil }
            self.init(node: node, start: start, length: length, text: text)
        }

        func isStill(in focus: ContextReader.Focus) -> Bool {
            guard let node, let now = focus.node, now.isSame(as: node) else { return false }
            return focus.around.start == start && focus.around.selected == length && focus.around.selection == text
        }
    }

    /// Pastes a text and finds out whether an app took it.
    ///
    /// - The text goes nowhere when another app came to the front, or when the
    ///   keyboard surely is not in a text field. It stays on the clipboard then.
    /// - `joinsOwn` puts a space in front when the app does not show the text
    ///   around the cursor and Sotto's own last paste is right before it.
    /// - `text` is asked for at the last moment, with what is around the cursor.
    static func land(
        in target: Target, on place: LandingOutlet, focus known: ContextReader.Focus? = nil, over: Over? = nil, after: AfterPaste,
        autoPaste: Bool = true, isHeld: () -> Bool = { false }, isStopped: () -> Bool = { false },
        isNextWaiting: () -> Bool = { false }, joinsOwn: Bool = false, onLate: @escaping @MainActor (Landing) -> Void = { _ in }, text: (ContextReader.Focus) -> String
    ) async -> Landed {
        guard !isStopped() else { return Landed(.stopped, "") }
        let clicks = OwnPaste.counts().clicks
        var focus = known ?? ContextReader.Focus()
        func stays(_ landing: Landing) -> Landed {
            let text = text(ContextReader.Focus())
            let whole = joined(text)
            PasteTransaction.put(whole, on: place.clipboard)
            let count = place.clipboard.changeCount
            if isNextWaiting() { unseen = (whole, { place.clipboard.changeCount == count }) }
            var landed = Landed(landing, text)
            landed.hasEarlier = whole != text
            return landed
        }
        guard autoPaste, canPaste else {
            await pending?.finish(after)
            return stays(.copied)
        }
        func isAnother() -> Bool { target.processID != nil && place.front().map { !place.isSameApp($0, target) } ?? false }
        var isFresh = known != nil
        var saved: ClipboardSnapshot?
        repeat {
            while isHeld() {
                isFresh = false
                guard !isStopped() else { return Landed(.stopped, "") }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            // A keystroke still waits in that app: it has to get its own text first.
            while let waiting = open, waiting.app == place.front(), !waiting.transaction.isRead, Date() < waiting.until {
                isFresh = false
                guard !isStopped() else { return Landed(.stopped, "") }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if let waiting = open, waiting.app == place.front(), !waiting.transaction.isRead {
                // It still does. A second one would make both paste this text.
                guard let app = waiting.app, await place.isAnswering(app) else { return stays(.unread) }
            }
            open = nil
            if let last = pending, !last.isSettled {
                isFresh = false
                await last.finish(after)
            }
            if isAnother() { return stays(.moved) }
            if !isFresh, target.mayRead, let front = place.front() { focus = await place.focus(front, target.bundleID) }
            isFresh = true
            saved = after == .putBack ? await ClipboardSnapshot.take(place.clipboard) : nil
            // A panel that surely belongs to another app, or to Sotto, has opened
            // since and has the keyboard. No answer, or a doubtful one, is the app in front.
            if let wanted = target.keyboardID, let front = place.front(), let now = await place.keyboard(front), now != front, now != wanted { return stays(.moved) }
        } while isHeld()
        guard !isStopped() else { return Landed(.stopped, "") }
        if isAnother() { return stays(.moved) }
        // Many web apps take a paste while a button or a message has the
        // keyboard. Only the Finder makes a file of it, and only what macOS
        // marks as a password field surely is one.
        if focus.isPassword || focus.around.kind == .notText && target.bundleID == "com.apple.finder" { return stays(.noField) }

        if let over {
            // The last look: only what was selected when the owner spoke is replaced.
            guard target.mayRead, let front = place.front() else { return stays(.changed) }
            focus = await place.focus(front, target.bundleID)
            guard !isStopped() else { return Landed(.stopped, "") }
            guard place.front() == front, over.isStill(in: focus) else { return stays(.changed) }
        }

        // From here to the keystroke nothing else gets a turn.
        var fitted = text(focus)
        if joinsOwn, OwnPaste.isNeeded(focus.around, bundleID: target.bundleID) { fitted = OwnPaste.continued(fitted, in: place.front()) }
        if saved?.count != place.clipboard.changeCount { saved = nil }
        let transaction = PasteTransaction(fitted, on: place.clipboard, keeping: saved)
        pending = transaction
        transaction.pressed()
        guard place.press(.paste) else {
            transaction.leave()
            return Landed(.copied, fitted)
        }
        let app = place.front()
        var (landing, seen) = await wait(for: transaction, focus: focus)
        let isSeen = seen != nil
        if landing == .unread, let app, !(await place.isAnswering(app)) { landing = .waiting }
        // Tried all the same: macOS may ask the owner now, and its answer is only a hint.
        if landing == .unread, !place.mayControl(target.bundleID) { landing = .notAllowed }
        transaction.isSeen = isSeen
        if landing.isPasted { OwnPaste.landed(fitted, in: app) } else { OwnPaste.forget() }
        if landing == .unread || landing == .waiting || landing == .notAllowed {
            transaction.staysForOwner = true
            unseen = isNextWaiting() && landing != .waiting ? (fitted, { !transaction.isReplaced }) : nil
            let end = Date().addingTimeInterval(lateLimit)
            if landing == .waiting { open = (transaction, app, end) }
            let first = landing
            Task { @MainActor in
                while !transaction.isRead, !transaction.isSettled, Date() < end { try? await Task.sleep(nanoseconds: 50_000_000) }
                if transaction.isRead { onLate(.read) } else if first == .waiting { onLate(.unread) }
                // The owner was told that it is on the clipboard.
                if !transaction.isSettled { transaction.leave() }
            }
        } else {
            Task { @MainActor in
                if landing == .sent { try? await Task.sleep(nanoseconds: 700_000_000) }
                await transaction.finish(after)
            }
        }
        var landed = Landed(landing, fitted, focus)
        // The window of a field nobody may look into is only asked for before Return.
        landed.field = target.field.map {
            $0.isBlind || $0.hasNoField && focus.node == nil ? .same : $0.match(FieldPlace(node: focus.node, label: target.comparesName ? focus.around.label : nil))
        } ?? .unknown
        landed.isSeen = isSeen
        landed.clicks = clicks
        landed.start = seen?.start
        return landed
    }

    /// Whether this field shows its text, so that a paste can be seen in it.
    /// One that is empty right after a paste shows nothing: a terminal drawn on a canvas does that.
    private static func shows(_ focus: ContextReader.Focus) async -> Bool {
        guard let node = focus.node, focus.around.kind.takesText, focus.around.before != nil else { return false }
        return await ContextReader.offMain { FieldText(node).map { $0.length > 0 && !$0.isOnlyPlaceholder } ?? false }
    }

    /// How it ended, and whether the field showed the text. A read alone says
    /// that somebody read it, and that may have been a clipboard history app.
    private static func wait(for transaction: PasteTransaction, focus: ContextReader.Focus) async -> (Landing, PastedPlace?) {
        let end = Date().addingTimeInterval(patience)
        while Date() < end {
            if transaction.isReplaced { return (.sent, nil) }
            if transaction.isRead || transaction.wasReadEarly {
                // A terminal behind a hidden field: there is nothing to look for.
                if focus.around.isTerminal { return (transaction.isRead ? .read : .sent, nil) }
                if let place = await PastedPlace.find(transaction.text, in: focus, within: 0.35) { return (.read, place) }
                if await !shows(focus) { return (transaction.isRead ? .read : .sent, nil) }
                // The field can be read and does not show it yet.
                if let place = await PastedPlace.find(transaction.text, in: focus, within: max(0, end.timeIntervalSinceNow)) { return (.read, place) }
                return (.sent, nil)
            }
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
        return (.unread, nil)
    }

    /// Presses Return where a text just arrived, and only there. Not when the
    /// keyboard is in another field than at key down, and not when nobody knows:
    /// a message to the wrong person cannot be taken back. Where Sotto may never
    /// look, and in an app that names no field in either moment, the app and its
    /// window decide.
    static func send(after landed: Landed, in target: Target, on place: LandingOutlet, isStopped: () -> Bool = { false }) async -> Bool {
        guard landed.landing.isConfirmed, landed.field == .same else { return false }
        if !landed.isSeen {
            // Only where the field cannot tell. Otherwise the message would go out without the text.
            if await shows(landed.focus) { return false }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        // The last look, a moment before the key: a click may have come in between.
        for _ in 0..<looks {
            let (before, asked) = (OwnPaste.counts(), Date())
            guard let app = place.front(), await isStillThere(target, app, on: place) else { return false }
            // From here to the key nothing else gets a turn.
            guard !isStopped(), let front = place.front(), front == app, target.processID.map({ $0 == front }) ?? false else { return false }
            let after = OwnPaste.counts()
            // An app may still be busy with a click when it is asked, so the answer
            // says nothing about one: whoever clicked since the paste may be anywhere.
            if let clicks = landed.clicks, clicks != after.clicks { return false }
            // Held up, or a key came in between: the answer is about a moment ago.
            guard Date().timeIntervalSince(asked) < fresh, before.keys == after.keys else { continue }
            // What comes next begins a line of its own.
            OwnPaste.forget()
            return place.press(.return)
        }
        return false
    }

    /// How old the last look may be when Return is pressed, and how often it is taken again.
    static let fresh = 0.15
    private static let looks = 5


    /// The keyboard is in the field of key down, in a window that shows the same.
    private static func isStillThere(_ target: Target, _ app: pid_t, on place: LandingOutlet) async -> Bool {
        if let field = target.field, field.isBlind { return field.match(FieldPlace(window: await place.window(app))) == .same }
        // An app that named no field: its window first, then whether it still names none.
        var window: Int?
        if target.field?.hasNoField == true {
            window = await place.window(app)
            guard await place.isAnswering(app) else { return false }
        }
        // The title first: what has the keyboard is the last question before the key.
        if target.comparesTitle, let title = target.title, let node = target.field?.node,
            await ContextReader.offMain({ FieldPlace.isAnotherTitle(title, node.node(kAXWindowAttribute)?.string(kAXTitleAttribute)) }) { return false }
        var focused: FieldNode?
        if let ask = place.focused { focused = await ask(app) } else { focused = await place.focus(app, target.bundleID).node }
        if let field = target.field, field.hasNoField { return field.match(FieldPlace(node: focused, hasNoField: focused == nil, window: window)) == .same }
        return FieldPlace(node: target.field?.node).match(FieldPlace(node: focused)) == .same
    }

    private static func sendPasteKeystroke() -> Bool {
        guard !AppModel.isSelfTest else { return false }
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyV: CGKeyCode = 9
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false)
        else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// Shows the macOS prompt that sends the user to the Accessibility pane.
    static func requestAccessibility() {
        guard !Practice.isOn else { return }
        var options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        // Asks for all apps, not for a choice of them.
        if #available(macOS 27.3, *) { options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = kAXTrustedCheckTargetAllApplications as String }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openMicrophoneSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    static func openAutomationSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    /// Paste from Other Apps, since macOS 15.4.
    static func openPasteboardSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")
    }

    private static func open(_ string: String) {
        if !Practice.isOn, let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

/// How a delivery ended. Saved with the dictation by its name.
enum Landing: String {
    /// An app read the text after the keystroke.
    case read
    /// The field shows the text.
    case seen
    /// Sent, and nobody can tell. As 3.0 did every time.
    case sent
    /// The app is busy and has not looked at it yet.
    case waiting
    /// No app wanted it. It is on the clipboard.
    case unread
    /// Another app is in front than when the dictation began.
    case moved
    /// The keyboard was not in a text field.
    case noField
    /// What was to be replaced is not selected any more.
    case changed
    /// macOS lets Sotto type only in chosen apps, and this is not one of them.
    case notAllowed
    /// Pasting is off or not allowed.
    case copied
    case stopped

    var isConfirmed: Bool { self == .read || self == .seen }
    /// What History marks as pasted.
    var isPasted: Bool { isConfirmed || self == .sent }

    /// For the pill.
    var message: String {
        switch self {
        // "Sent" is only for a message, once Return was pressed.
        case .read, .seen, .sent: return "Pasted"
        case .copied, .stopped: return "Copied"
        case .waiting: return "Waiting for the app to take it"
        case .unread: return "Not pasted. Press \u{2318}V where you want it"
        case .moved: return "Something else is in front. Press \u{2318}V to paste"
        case .changed: return "The selection changed. Press \u{2318}V to paste"
        case .notAllowed: return "macOS keeps Sotto out of this app. Press \u{2318}V"
        case .noField: return "No text field. Press \u{2318}V to paste"
        }
    }
    /// The text waits on the clipboard although it was meant to be pasted.
    var needsPaste: Bool { [.unread, .moved, .noField, .notAllowed, .changed].contains(self) }
}

/// A delivery, and where it went. In memory only.
struct Landed {
    var landing: Landing
    /// As it was pasted.
    var text: String
    var focus: ContextReader.Focus
    /// The text before it is on the clipboard too: there was no chance to paste it.
    var hasEarlier = false
    /// The field showed the text after the paste.
    var isSeen = false
    /// Whether it is the field of key down.
    var field = FieldPlace.Match.unknown
    /// How many clicks macOS had counted before the paste.
    var clicks: UInt32?
    /// Where it was seen.
    var start: Int?

    init(_ landing: Landing, _ text: String, _ focus: ContextReader.Focus = .init()) {
        (self.landing, self.text, self.focus) = (landing, text, focus)
    }
}

/// Finds a pasted text again in its field.
struct PastedPlace: @unchecked Sendable {
    let node: FieldNode
    /// Where it starts, how long it is there, and how much text there is behind it.
    var start: Int
    var length: Int
    var behind: Int
    /// As the field shows it: an editor may have made paragraphs of its lines.
    let text: String
    /// What surrounds it, to notice when it moves.
    var before: String
    var after: String

    /// `isExact` only looks where the text was seen before: another "yes" nearby is not Sotto's.
    /// Looks for up to `seconds`: the app reads the text first and shows it a moment later.
    static func find(_ text: String, in focus: ContextReader.Focus, within seconds: Double = 0, isExact: Bool = false) async -> PastedPlace? {
        guard let node = focus.node, focus.around.kind.takesText, !text.isEmpty else { return nil }
        let hint = focus.around.start ?? 0
        return await ContextReader.offMain {
            let end = Date().addingTimeInterval(seconds)
            repeat {
                // Where the cursor was, or a little off: an app may change line ends or add a space.
                if let field = FieldText(node), let range = field.find(text, near: hint), abs(range.location - hint) <= (isExact ? 0 : 80) {
                    let stop = range.location + range.length
                    return PastedPlace(
                        node: node, start: range.location, length: range.length, behind: field.length - stop,
                        text: text.contains("\n") ? field.slice(range.location, stop).map(FieldReader.clean) ?? text : text,
                        before: field.slice(max(0, range.location - 24), range.location) ?? "",
                        after: field.slice(stop, min(field.length, stop + 24)) ?? "")
                }
                Thread.sleep(forTimeInterval: 0.03)
            } while Date() < end
            return nil
        }
    }

    /// What stands there now, or nil when the text around it is no longer the same.
    func now() -> (text: String, fieldIsEmpty: Bool)? { FieldText(node).flatMap(now(in:)) }

    /// The same, in a text that was just read.
    func now(in field: FieldText) -> (text: String, fieldIsEmpty: Bool)? {
        if field.length == 0 || field.isOnlyPlaceholder { return ("", true) }
        let end = field.length - behind
        guard end >= start, start <= field.length, field.slice(max(0, start - 24), start) == before,
            field.slice(end, min(field.length, end + 24)) == after, let text = field.slice(start, end)
        else { return nil }
        return (FieldReader.clean(text), false)
    }
}
