import AppKit
import ApplicationServices

/// What is being read about the app in front, while the owner talks. Sources
/// add to it from any thread; whoever needs it takes what is there by then.
final class ContextReading: @unchecked Sendable {
    /// The longest anything waits for it, counted from key down.
    static let budget = 0.3

    private let lock = NSLock()
    private var found: DictationContext
    private var open = 0
    private let deadline: Date

    init(_ start: DictationContext, budget: Double = ContextReading.budget) {
        found = start
        deadline = Date().addingTimeInterval(budget)
    }

    var current: DictationContext { lock.withLock { found } }
    func update(_ change: (inout DictationContext) -> Void) { lock.withLock { change(&found) } }

    fileprivate func began() { lock.withLock { open += 1 } }
    fileprivate func ended() { lock.withLock { open -= 1 } }
    private var isDone: Bool { lock.withLock { open == 0 } }

    /// What was found, once every source is done or the budget is spent. After
    /// all but the shortest dictation this returns at once.
    func value() async -> DictationContext {
        while !isDone, Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        return current
    }
}

/// Starts at key down. The name and id of the app in front are known at once;
/// everything that has to ask another app runs off the main thread.
enum ContextReader {
    /// Reads one thing and hands it over with `reading.update`. It checks its
    /// own feature switch and `Practice.isOn`, skips secure fields, and may
    /// block: it has a thread of its own.
    typealias Source = @Sendable (_ app: pid_t, _ reading: ContextReading) -> Void

    /// Sources that need no settings. The field and the window are read by `window`.
    static let sources: [Source] = []

    @MainActor
    static func start(_ settings: AppSettings) -> ContextReading {
        if Practice.isOn { return ContextReading(practice) }
        let app = NSWorkspace.shared.frontmostApplication
        let start = DictationContext(
            appName: app?.localizedName, bundleID: app?.bundleIdentifier, appKind: app?.bundleIdentifier.map(AppKind.init),
            processID: app?.processIdentifier)
        // The self test may run while the owner works: it looks at nothing of theirs.
        guard !AppModel.isSelfTest else { return ContextReading(start) }
        var sources = sources
        if settings.isOn(.cursorLanding) {
            let own = ownKeyboard
            sources.append { front, reading in
                let id = own ?? keyboard(AXNode.focusedAnywhere?.processID, front: front)
                reading.update { $0.keyboardID = id }
            }
        }
        if settings.isOn(.cursorContext), mayRead(app?.bundleIdentifier, settings) {
            sources.append(window(bundleID: app?.bundleIdentifier, names: settings.isOn(.cursorNames)))
        } else {
            sources.append(blind)
        }
        let reading = read(start, app: app?.processIdentifier, sources: sources)
        // Whoever switches apps and talks at once is still in the old one for a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + settling) {
            guard let app = NSWorkspace.shared.frontmostApplication else { return }
            let pid = app.processIdentifier
            let isNew = reading.current.processID != pid
            reading.update { arrived(pid, app.bundleIdentifier, app.localizedName, &$0) }
            // Which field it is meant for: without that nothing would be sent there.
            guard isNew else { return }
            let mayLook = settings.isOn(.cursorContext) && mayRead(app.bundleIdentifier, settings) && !FieldReader.isSecureInputOn
            DispatchQueue.global(qos: .userInitiated).async {
                guard mayLook else { return blind(pid, reading) }
                let place = place(in: pid, bundleID: app.bundleIdentifier)
                reading.update { if $0.processID == pid { $0.place = place } }
            }
        }
        return reading
    }

    static let settling = 0.25

    /// Another app came to the front right after key down: the dictation is
    /// meant for that one, and what was read in the other says nothing about it.
    static func arrived(_ pid: pid_t, _ bundleID: String?, _ name: String?, _ context: inout DictationContext) {
        guard context.processID != pid else { return }
        context.forgetScreen()
        (context.processID, context.bundleID, context.appName, context.keyboardID, context.field) = (pid, bundleID, name, nil, nil)
        context.appKind = bundleID.map(AppKind.init)
    }

    static func read(
        _ start: DictationContext, app: pid_t?, sources: [Source], budget: Double = ContextReading.budget
    ) -> ContextReading {
        let reading = ContextReading(start, budget: budget)
        guard let app else { return reading }
        for source in sources {
            reading.began()
            DispatchQueue.global(qos: .userInitiated).async {
                source(app, reading)
                reading.ended()
            }
        }
        return reading
    }

    /// The app in front, without looking into it.
    @MainActor
    static func front(_ place: OutputService.LandingOutlet) -> DictationContext {
        let pid = place.front()
        let app = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        return DictationContext(
            appName: app?.localizedName, bundleID: app?.bundleIdentifier, appKind: app?.bundleIdentifier.map(AppKind.init), processID: pid)
    }

    // MARK: Which apps

    /// Never looked into, whatever the owner chose.
    private static let own = ["app.sotto.Sotto", Practice.bundleID]

    /// `cursor.context` is on and the app is not on the owner's list.
    @MainActor
    static func mayRead(_ bundleID: String?, _ settings: AppSettings) -> Bool {
        guard let id = bundleID?.lowercased() else { return true }
        return !(own + settings[.neverReadApps]).contains { listed in
            let listed = listed.lowercased()
            return id == listed || id.hasPrefix(listed + ".")
        }
    }

    // MARK: The window

    /// How long the whole reading may take.
    static let limit = 0.25

    /// Where Sotto may not look: only which window it is.
    static let blind: Source = { pid, reading in
        let window = frontWindow(of: pid)
        reading.update { if $0.processID == pid { $0.place = FieldPlace(isBlind: true, window: window) } }
    }

    /// What the app names as having the keyboard, or else what macOS does.
    static func focusedField(in pid: pid_t) -> FieldNode? {
        if let field = FieldReader.focused(in: AXNode.app(pid)) { return field }
        let anywhere = AXNode.focusedAnywhere
        return isElsewhere(anywhere, than: pid) ? nil : anywhere
    }

    /// Whether the app answers at all. One that is too busy to say what has the keyboard has not said that nothing does.
    static func isAnswering(_ pid: pid_t) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(AXNode.app(pid).element, kAXRoleAttribute as CFString, &role) != .cannotComplete
    }

    /// Where a text is meant for. Nil, which is doubt, when the app did not answer.
    static func place(_ field: FieldNode?, label: String?, isAnswering: @autoclosure () -> Bool, window: @autoclosure () -> Int?) -> FieldPlace? {
        if let field { return FieldPlace(node: field, label: label) }
        return isAnswering() ? FieldPlace(hasNoField: true, window: window()) : nil
    }

    private static func place(in pid: pid_t, bundleID: String?) -> FieldPlace? {
        let field = focusedField(in: pid)
        let around = field.map { FieldReader.around($0, bundleID: bundleID) }
        if around?.kind == .secure { return nil }
        return place(field, label: around?.label, isAnswering: isAnswering(pid), window: frontWindow(of: pid))
    }

    /// The number of the app's window in front. Asks macOS and not the app, and nothing about what is in it.
    static func frontWindow(of pid: pid_t) -> Int? {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.first { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }?[kCGWindowNumber as String] as? Int
    }

    static func window(bundleID: String?, names: Bool) -> Source {
        { pid, reading in
            let deadline = Date().addingTimeInterval(limit)
            let app = AXNode.app(pid)
            // Terminals ask for secure input too. Only what kind of field it is may be known then.
            guard !FieldReader.isSecureInputOn else {
                let isPassword = FieldReader.focused(in: app).map(FieldReader.isPasswordField) ?? false
                reading.update { $0.field = isPassword ? .secure : .unknown }
                return isPassword ? () : blind(pid, reading)
            }
            // The keyboard is in a panel of another app: what is in front says nothing about it.
            if isElsewhere(AXNode.focusedAnywhere, than: pid) { return reading.update { $0.field = .unknown } }
            let field = Electron.focused(in: app, pid: pid, until: deadline)
            if field == nil {
                let place = place(in: pid, bundleID: bundleID)
                reading.update { if $0.processID == pid { $0.place = place } }
            }
            look(app, field: field, bundleID: bundleID, names: names, until: deadline, reading)
        }
    }

    /// Fills in the field first and names last, so that what matters most is
    /// there when the time is up.
    static func look(_ app: FieldNode, field: FieldNode?, bundleID: String?, names: Bool, until deadline: Date, _ reading: ContextReading) {
        let around = field.map { FieldReader.around($0, bundleID: bundleID) } ?? .init()
        reading.update {
            $0.field = around.kind
            // Everything that knows about terminals goes by the kind of app.
            if around.kind.takesText, let field, FieldReader.isTerminal(field) { $0.appKind = .terminal }
            ($0.before, $0.selection, $0.after) = (around.before, around.selection, around.after)
            if let field { $0.place = around.kind == .secure ? nil : FieldPlace(node: field, label: around.label) }
            if let start = around.start, let length = around.selected, length > 0 { $0.selected = Selected(node: field, start: start, length: length) }
        }
        // A window that asks for a password is nobody's business.
        guard around.kind != .secure, Date() < deadline else { return }
        let window = field?.node(kAXWindowAttribute) ?? app.node(kAXFocusedWindowAttribute)
        let title = window?.string(kAXTitleAttribute)
        let document = window?.string(kAXDocumentAttribute)
        reading.update {
            $0.windowTitle = title
            $0.document = document
        }
        guard names, let window, Date() < deadline else { return }
        let near = [around.selection, around.before.map { String($0.suffix(600)) }, around.after.map { String($0.prefix(300)) }, title].compactMap { $0 }
        let texts = FieldReader.windowText(of: window, except: field, until: deadline)
        let found = ScreenNames.pick(near: near, window: texts)
        reading.update { $0.names = found.isEmpty ? nil : found }
    }

    // MARK: At delivery

    /// Where the keyboard is right now. Asked again just before the paste,
    /// because a lot can happen between key down and the text.
    struct Focus: @unchecked Sendable {
        var node: FieldNode?
        var around = FieldReader.Around()
        /// macOS itself marks it as a password field. A label alone does not count.
        var isPassword = false
    }

    static func focus(_ pid: pid_t, bundleID: String?) async -> Focus {
        await offMain {
            look(
                in: FieldReader.focused(in: AXNode.app(pid)), anywhere: AXNode.focusedAnywhere, front: pid, bundleID: bundleID,
                isSecureInputOn: FieldReader.isSecureInputOn)
        }
    }

    // MARK: Who has the keyboard

    /// Sotto itself, when one of its panels takes what is typed.
    @MainActor
    static var ownKeyboard: pid_t? { NSApp.keyWindow == nil ? nil : getpid() }

    /// `focused` belongs to the app in front, or surely to a panel of another
    /// app. Whatever is not sure counts as the one in front.
    static func keyboard(_ focused: pid_t?, front: pid_t, face: (pid_t) -> AppFace? = { AppFace($0) }) -> pid_t? {
        guard let focused else { return nil }
        return focused != front && face(focused)?.isSurelyAnother(than: face(front)) == true ? focused : front
    }

    /// Some other process has the keyboard, although this one is in front.
    static func isElsewhere(_ node: FieldNode?, than front: pid_t, face: (pid_t) -> AppFace? = { AppFace($0) }) -> Bool {
        node?.processID.map { keyboard($0, front: front, face: face) != front } ?? false
    }

    /// `field` is what the app in front calls focused, `anywhere` what has the keyboard on this Mac.
    static func look(in field: FieldNode?, anywhere: FieldNode?, front: pid_t, bundleID: String?, isSecureInputOn: Bool, face: (pid_t) -> AppFace? = { AppFace($0) }) -> Focus {
        let isElsewhere = isElsewhere(anywhere, than: front, face: face)
        let node = isElsewhere ? anywhere : field ?? anywhere
        if let node, FieldReader.isPasswordField(node) { return Focus(around: .init(kind: .secure), isPassword: true) }
        // While an app keeps what is typed to itself, and in a panel in front of
        // the app, nothing is read and nothing refused: as in 3.0.
        guard !isSecureInputOn, !isElsewhere, let node else { return Focus() }
        return Focus(node: node, around: FieldReader.around(node, bundleID: bundleID))
    }

    /// Runs something that asks another app, away from the main thread.
    static func offMain<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: work()) }
        }
    }

    // MARK: Practice

    /// The practice copy looks at no app: this is all made up.
    static let practice = DictationContext(
        appName: "Mail", bundleID: "com.apple.mail", windowTitle: "Re: Greenhouse roof", appKind: .mail, field: .text,
        before: "Hi Priya, thanks for the plan. ", after: "", selection: "", names: ["Priya", "Marek", "Harborline", "Seedbook"])
}

/// Apps built on Electron keep their contents from Accessibility until asked
/// (electronjs.org, "Accessibility"). Asked once per launch of the app.
enum Electron {
    private static let lock = NSLock()
    private static var known: [pid_t: Bool] = [:]

    private static func isElectron(_ pid: pid_t) -> Bool {
        if let known = lock.withLock({ known[pid] }) { return known }
        let folder = NSRunningApplication(processIdentifier: pid)?.bundleURL?.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        let answer = folder.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        lock.withLock { known[pid] = answer }
        return answer
    }

    static func focused(in app: AXNode, pid: pid_t, until deadline: Date) -> FieldNode? {
        let first = FieldReader.focused(in: app)
        guard isElectron(pid) else { return first }
        if let first, FieldReader.kind(of: first).takesText { return first }
        AXUIElementSetAttributeValue(app.element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        // The tree takes a moment to appear, the first time.
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
            if let node = FieldReader.focused(in: app), FieldReader.kind(of: node) != .unknown { return node }
        }
        return first
    }
}
