import AppKit
import Foundation

/// `--selftest --only landing`: from a finished text to the field and back.
/// The clipboard is one of its own, and the app is a text view in a window
/// that is never shown to anybody and never in front.
@MainActor
enum LandingTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let settings = model.settings
        let saved = (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled)
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = (false, false, false, false, false)
        defer {
            (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = saved
            OutputService.outlet = OutputService.system
            LastPaste.now = nil
        }
        await clipboard(check)
        await landing(model, check)
        await dictating(model, check)
        await sending(model, check)
        await learning(model, check)
        await swapping(model, check)
        await shortcuts(model, check)
        await switchedOff(model, check)
        await copiedInARow(model, check)
        await heldKeys(model, check)
        await behindItself(model, check)
    }

    // MARK: Behind its own text

    /// Two dictations in a row where the app does not show what is around the cursor.
    private static func behindItself(_ model: AppModel, _ check: SafetyTests.Check) async {
        let terminal = "com.apple.Terminal", canvas = "com.example.canvas"
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        desk.controller.keysHeld = { false }
        var counts = OwnPaste.Counts()
        OwnPaste.counts = { counts }
        var clock = Date()
        OwnPaste.now = { clock }
        defer {
            OwnPaste.forget()
            OwnPaste.counts = OwnPaste.system
            OwnPaste.now = Date.init
        }
        /// Pastes one text, does something, pastes another. Returns the second as it arrived.
        func second(_ first: String = "Run the tests.", _ next: String = "Then push it.", in bundleID: String, showsEmpty: Bool = false, field: CursorTests.FakeNode? = nil, _ act: (App) -> Void = { _ in }) async -> String {
            OwnPaste.forget()
            let app = App()
            app.kind = showsEmpty ? nil : .unknown
            if showsEmpty { app.field = CursorTests.FakeNode("AXTextArea", "") }
            if let field { (app.kind, app.field) = (nil, field) }
            OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: app.outlet)
            var arrived = ""
            var outlet = app.outlet
            outlet.press = { key in
                // Sotto's own Command-V is counted by macOS too.
                counts.keys += 1
                if key == .paste { arrived = app.clipboard.string(forType: .string) ?? "" }
                return true
            }
            OutputService.outlet.landing = outlet
            hears(desk, app, [first, next], app: bundleID)
            await desk.dictate(holding: 0.32)
            await desk.settle()
            counts.sinceKey = 5
            act(app)
            // The shortcut's own press.
            counts.keys += 1
            counts.sinceKey = 0.01
            await desk.dictate(holding: 0.32)
            await desk.settle()
            return arrived
        }
        func expect(_ name: String, _ got: String, _ wanted: String) { check(name, got == wanted, "[\(got)]") }
        expect("a Return in between: no space in a terminal", await second(in: terminal) { _ in counts.keys += 1 }, "Then push it.")
        expect("two dictations in a row in a terminal are apart", await second(in: terminal), " Then push it.")
        expect("also in an app that says nothing", await second(in: canvas), " Then push it.")
        expect("and in one that claims to be empty", await second(in: canvas, showsEmpty: true), " Then push it.")
        // Orca's terminals: a hidden field that holds some of what went through it.
        let orca = "com.stablyai.orca"
        func pane() -> CursorTests.FakeNode {
            let field = CursorTests.FakeNode("AXTextArea", "ls -la")
            field.strings["AXDOMClassList"] = "xterm-helper-textarea"
            field.strings["AXDescription"] = "Terminal input"
            return field
        }
        expect("two dictations in a row in a terminal of Orca are apart", await second(in: orca, field: pane()), " Then push it.")
        expect("after a Return there they are not", await second(in: orca, field: pane()) { _ in counts.keys += 1 }, "Then push it.")
        expect("nor after a click into another pane", await second(in: orca, field: pane()) { _ in counts.clicks += 1 }, "Then push it.")
        expect("a click in between: as in 3.0", await second(in: terminal) { _ in counts.clicks += 1 }, "Then push it.")
        expect("another app in between: as in 3.0", await second(in: terminal) { _ in OwnPaste.appCameToFront(777) }, "Then push it.")
        expect("the same app again changes nothing", await second(in: terminal) { OwnPaste.appCameToFront($0.front) }, " Then push it.")
        expect("another process: as in 3.0", await second(in: terminal) { $0.front = 101 }, "Then push it.")
        expect("after ten minutes: as in 3.0", await second(in: terminal) { _ in clock += 601 }, "Then push it.")
        expect("punctuation goes right behind", await second("Run the tests", ", then push it.", in: terminal), ", then push it.")
        func behind(_ first: String, _ next: String) -> String {
            OwnPaste.landed(first, in: 100)
            return OwnPaste.continued(next, in: 100)
        }
        expect("a new line needs no space", behind("Run the tests.", "\nThen push it."), "\nThen push it.")
        expect("neither does text after a new line", behind("Run the tests.\n", "Then push it."), "Then push it.")
        model.settings.setOn(.cursorFit, false)
        expect("switched off: as in 3.0", await second(in: terminal), "Then push it.")
        model.settings.setOn(.cursorFit, true)

        // Finish and send: the Return that Sotto presses ends the line.
        let sent = await second(in: terminal) { _ in }
        OwnPaste.landed("Run the tests.", in: 100)
        let app = App()
        var there = Landed(.read, "Run the tests.")
        there.field = .same
        _ = await OutputService.send(after: there, in: .init(processID: 100, field: FieldPlace(node: app.node)), on: app.outlet)
        check("after finish and send the next text begins a line", sent.hasPrefix(" ") && !OwnPaste.isBehind(in: 100), "")

        // Keys of Sotto's own, and others while one is held.
        func after(_ keys: () -> Void) -> Bool {
            OwnPaste.landed("one", in: 100)
            keys()
            return OwnPaste.isBehind(in: 100)
        }
        func space(repeats: UInt32, isCounted: Bool = true) {
            counts.keys += isCounted ? 1 : 0
            counts.sinceKey = isCounted ? 0.01 : 3
            OwnPaste.ownKeyDown()
            counts.keys += repeats
        }
        check("the dictation shortcut itself is no key press", after { space(repeats: 30); OwnPaste.ownKeyUp() }, "")
        check("a Return just before the shortcut is", !after { counts.keys += 1; space(repeats: 0); OwnPaste.ownKeyUp() }, "")
        check("also if macOS does not count the shortcut itself", !after { counts.keys += 1; space(repeats: 0, isCounted: false); OwnPaste.ownKeyUp() }
            && after { space(repeats: 0, isCounted: false); OwnPaste.ownKeyUp() }, "")
        check("a Return right after it is", !after { space(repeats: 3); OwnPaste.ownKeyUp(); counts.keys += 1 }, "")
        check("another key while it is held is", !after { space(repeats: 3); OwnPaste.otherKey(); OwnPaste.ownKeyUp() }, "")
        check("a click while it is held is", !after { space(repeats: 3); counts.clicks += 1; OwnPaste.ownKeyUp() }, "")
        check("a missed release counts as a key", !after { space(repeats: 3) }, "")
        check("finish and send is no key press of the app", after { counts.keys += 1; counts.sinceKey = 0.01; OwnPaste.ownKeyPressed() }, "")
        check("Return alone is not Sotto's, with Control and Option it is", !Hotkeys.isOwn(36, []) && Hotkeys.isOwn(36, [.control, .option]) && Hotkeys.isOwn(49, []), "")
    }

    // MARK: Two at once

    /// Without pasting, the clipboard is the only way a text arrives.
    private static func copiedInARow(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        defer { settings.setOn(.cursorLanding, true) }
        for isNew in [true, false] {
            settings.setOn(.cursorLanding, isNew)
            let app = App()
            guard let desk = try? desk(model, app) else { return check("a dictation desk", false, "") }
            var copied = ""
            OutputService.outlet.canPaste = { false }
            OutputService.outlet.copy = { copied = $0 }
            OutputService.outlet.changeCount = { 0 }
            func clipboard() -> String { isNew ? app.clipboard.string(forType: .string) ?? "" : copied }
            let name = isNew ? "" : ", also in 3.0's way"
            hears(desk, app, ["First text.", "Second text.", "Third text."])
            await desk.dictate()
            await DictationTests.pause(0.1)
            await desk.dictate(holding: 0.8)
            await desk.settle()
            check("two copied before one could be pasted are both on the clipboard\(name)", clipboard() == "First text.\nSecond text.", clipboard())
            check("History keeps them apart\(name)", desk.store.items.map(\.deliveredText) == ["Second text.", "First text."], "")
            await DictationTests.wait(4) { desk.controller.phase == .idle }
            await desk.dictate()
            await desk.settle()
            check("one that was announced is replaced as always\(name)", clipboard() == "Third text.", clipboard())
        }
    }

    /// A text waits until every key of every trigger is up.
    private static func heldKeys(_ model: AppModel, _ check: SafetyTests.Check) async {
        let app = App()
        guard let desk = try? desk(model, app) else { return check("a dictation desk", false, "") }
        var isHeld = true
        desk.controller.keysHeld = { isHeld }
        hears(desk, app, ["one", "two", "three", "four"])
        await desk.dictate()
        await DictationTests.pause(0.6)
        let early = app.pressed.count
        isHeld = false
        await desk.settle()
        check("a text waits for the other keys too", early == 0 && app.pressed == [.paste], "\(early) early")
        isHeld = true
        app.pressed = []
        let start = Date()
        await desk.dictate()
        await desk.settle()
        check("but not forever", app.pressed == [.paste] && Date().timeIntervalSince(start) < 5, "")
        isHeld = false

        // Control-Option and Space both start: Space comes up, the other two stay down.
        app.pressed = []
        let keys = ModifierHotkey(controller: desk.controller, settings: model.settings, permissions: model.permissions, listens: false)
        let held = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags([.control, .option]).rawValue | 0x0001 | 0x0020)
        keys.handle(type: .flagsChanged, flags: held)
        desk.controller.hotkeyDown()
        await DictationTests.pause(0.4)
        desk.controller.hotkeyUp()
        await DictationTests.pause(0.8)
        let between = app.pressed.count
        keys.handle(type: .flagsChanged, flags: [])
        await desk.settle()
        check("one trigger let go is not both", between == 0 && app.pressed == [.paste], "\(between) early")

        app.pressed = []
        desk.controller.hotkeyDown()
        await DictationTests.pause(0.4)
        desk.controller.finishAndSend()
        desk.controller.isShortcutKeyDown = { false }
        await desk.settle()
        check("a release that macOS missed does not hold up the text", app.pressed.first == .paste, "\(app.pressed)")
    }

    // MARK: Made-up parts

    /// A view of this process, asked the way another app would be.
    class ViewNode: FieldNode, @unchecked Sendable {
        let view: NSTextView
        init(_ view: NSTextView) { self.view = view }

        private func onMain<T>(_ work: @MainActor () -> T) -> T {
            Thread.isMainThread ? MainActor.assumeIsolated(work) : DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
        }
        func string(_ attribute: String) -> String? {
            onMain {
                switch attribute {
                case "AXRole": return view.accessibilityRole()?.rawValue
                case "AXSubrole": return view.accessibilitySubrole()?.rawValue
                case "AXValue": return view.string
                default: return nil
                }
            }
        }
        func int(_ attribute: String) -> Int? { onMain { attribute == "AXNumberOfCharacters" ? view.accessibilityNumberOfCharacters() : nil } }
        func range(_ attribute: String) -> NSRange? { onMain { attribute == "AXSelectedTextRange" ? view.accessibilitySelectedTextRange() : nil } }
        func text(in range: NSRange) -> String? { onMain { view.accessibilityString(for: range) } }
        func isSettable(_ attribute: String) -> Bool { onMain { view.isEditable } }
        func select(_ range: NSRange) -> Bool {
            onMain {
                view.setAccessibilitySelectedTextRange(range)
                return true
            }
        }
        func node(_ attribute: String) -> FieldNode? { nil }
        var children: [FieldNode] { [] }
        func isSame(as other: FieldNode) -> Bool { (other as? ViewNode)?.view === view }
    }

    /// An app with one text view that pastes when it is told to.
    @MainActor
    final class App {
        let window = NSWindow(contentRect: NSRect(x: -9_000, y: -9_000, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        /// The one that has the keyboard.
        var view = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let clipboard = NSPasteboard(name: .init("app.sotto.selftest.\(UUID().uuidString)"))
        /// Nil: what a real app would answer. Set it to play another kind of field.
        var field: FieldNode?
        /// How the text view is asked, when it is not an ordinary one.
        var viewNode: ViewNode?
        /// What the editor makes of a text it is given.
        var changes: ((String) -> String)?
        var kind: FieldKind?
        var isPassword = false
        /// The app names nothing that has the keyboard, as a terminal that draws everything itself.
        var hasNoField = false
        var front: pid_t = 100
        /// The process at key down, when it is not the one in front.
        var began: pid_t?
        /// Seconds until it reads the clipboard; nil never does.
        var delay: Double? = 0.03
        var pressed: [Keys.Press] = []
        var looks = 0

        init(_ text: String = "", cursor: Int? = nil) {
            window.contentView?.addSubview(view)
            view.isRichText = false
            view.isAutomaticQuoteSubstitutionEnabled = false
            view.isAutomaticTextReplacementEnabled = false
            view.isAutomaticSpellingCorrectionEnabled = false
            set(text, cursor: cursor)
            clipboard.clearContents()
        }

        deinit { clipboard.releaseGlobally() }

        func set(_ text: String, cursor: Int? = nil) {
            view.string = text
            view.setSelectedRange(NSRange(location: cursor ?? text.utf16.count, length: 0))
        }

        /// As the owner would type it.
        func type(_ new: String, over old: String) {
            let range = (view.string as NSString).range(of: old)
            if range.location != NSNotFound { view.insertText(new, replacementRange: range) }
        }

        var node: FieldNode { field ?? viewNode ?? ViewNode(view) }

        var outlet: OutputService.LandingOutlet {
            OutputService.LandingOutlet(
                clipboard: clipboard, front: { [weak self] in self?.front },
                focus: { [weak self] _, _ in
                    guard let self else { return .init() }
                    self.looks += 1
                    if self.hasNoField { return .init() }
                    let node = self.node
                    var around = await ContextReader.offMain { FieldReader.around(node) }
                    if let kind = self.kind { around = .init(kind: kind) }
                    return .init(node: node, around: around, isPassword: self.isPassword)
                },
                press: { [weak self] key in
                    guard let self else { return false }
                    self.pressed.append(key)
                    if key == .delete, self.field == nil { self.view.deleteBackward(nil) }
                    if key == .paste, let delay = self.delay {
                        Task { @MainActor in
                            await DictationTests.pause(delay)
                            if let changes = self.changes, let text = self.clipboard.string(forType: .string) {
                                self.view.insertText(changes(text), replacementRange: self.view.selectedRange())
                            } else if self.field == nil { self.view.readSelection(from: self.clipboard, type: .string) } else { _ = self.clipboard.string(forType: .string) }
                        }
                    }
                    return true
                })
        }
    }

    /// A dictation desk whose texts land in `App`.
    static func desk(_ model: AppModel, _ app: App, app bundleID: String = "com.example.editor") throws -> DictationTests.Desk {
        let desk = try DictationTests.Desk(model)
        OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: app.outlet)
        desk.controller.keysHeld = { false }
        let hear = desk.controller.chain.steps[.hear]!
        desk.controller.chain.steps[.hear] = { draft, tools in
            var draft = draft
            place(&draft, app, bundleID)
            return await hear(draft, tools)
        }
        return desk
    }

    static func place(_ draft: inout Draft, _ app: App, _ bundleID: String) {
        draft.context.place = FieldPlace(node: app.node)
        (draft.context.processID, draft.context.bundleID, draft.context.appKind) = (app.began ?? app.front, bundleID, AppKind(bundleID: bundleID))
    }

    static func hears(_ desk: DictationTests.Desk, _ app: App, _ texts: [String], app bundleID: String = "com.example.editor") {
        desk.hears(texts)
        let hear = desk.controller.chain.steps[.hear]!
        desk.controller.chain.steps[.hear] = { draft, tools in
            var draft = draft
            place(&draft, app, bundleID)
            return await hear(draft, tools)
        }
    }

    // MARK: The clipboard

    private static func clipboard(_ check: SafetyTests.Check) async {
        let app = App()
        let board = app.clipboard
        let custom = NSPasteboard.PasteboardType("com.example.shape")
        func fill() {
            let one = NSPasteboardItem(), two = NSPasteboardItem()
            one.setString("the old text", forType: .string)
            one.setData(Data([1, 2, 3]), forType: .png)
            one.setData(Data([9]), forType: custom)
            two.setString("file:///tmp/plan.md", forType: .fileURL)
            board.clearContents()
            board.writeObjects([one, two])
        }
        func isOld() -> Bool {
            let items = board.pasteboardItems ?? []
            return items.count == 2 && items[0].string(forType: .string) == "the old text" && items[0].data(forType: .png) == Data([1, 2, 3])
                && items[0].data(forType: custom) == Data([9]) && items[1].string(forType: .fileURL) == "file:///tmp/plan.md"
        }
        fill()
        let first = PasteTransaction("dictated", on: board, keeping: ClipboardSnapshot(board))
        check("the text is marked for clipboard history apps to skip",
            board.types?.contains(PasteTransaction.marks[0]) == true && board.types?.contains(PasteTransaction.marks[1]) == true && !first.isRead, "")
        first.pressed()
        check("nothing is read before somebody reads it", !first.isRead && !first.wasReadEarly, "")
        let got = board.string(forType: .string)
        check("a read after the keystroke is a receipt", got == "dictated" && first.isRead, "")
        await first.finish(.putBack)
        check("text, picture, file and private forms come back", isOld(), "\(board.types ?? [])")

        let early = PasteTransaction("dictated", on: board, keeping: ClipboardSnapshot(board))
        _ = board.string(forType: .string)
        early.pressed()
        check("a read before the keystroke is not", !early.isRead && early.wasReadEarly, "")
        board.clearContents()
        board.setString("copied just now", forType: .string)
        early.settle(.putBack)
        check("something copied meanwhile stays", early.isReplaced && board.string(forType: .string) == "copied just now", "")

        fill()
        let kept = PasteTransaction("dictated", on: board, keeping: nil)
        kept.pressed()
        _ = board.string(forType: .string)
        await kept.finish(.keepDictation)
        check("the setting leaves the dictation on the clipboard", board.string(forType: .string) == "dictated" && board.pasteboardItems?.count == 1, "")
        board.clearContents()
        let empty = PasteTransaction("dictated", on: board, keeping: ClipboardSnapshot(board))
        empty.settle(.putBack)
        check("an empty clipboard is empty again", (board.pasteboardItems ?? []).isEmpty, "")
    }

    // MARK: Landing

    private static func landing(_ model: AppModel, _ check: SafetyTests.Check) async {
        func land(_ app: App, wanted: pid_t = 100, bundleID: String? = nil, _ text: String = "hello there", held: () -> Bool = { false }, late: @escaping @MainActor (Landing) -> Void = { _ in }) async -> Landing {
            OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: app.outlet)
            return await OutputService.land(
                in: .init(processID: wanted, bundleID: bundleID), on: app.outlet, after: .putBack, isHeld: held, onLate: late, text: { _ in text }).landing
        }
        func old(_ app: App) {
            app.clipboard.clearContents()
            app.clipboard.setString("old", forType: .string)
        }
        let app = App()
        old(app)
        let start = Date()
        let read = await land(app)
        let took = Date().timeIntervalSince(start)
        check("pasted is said when the app took the text", read == .read && app.view.string == "hello there" && read.message == "Pasted", String(format: "%@, %.0f ms", read.rawValue, took * 1_000))
        check("the text is still there right after", app.clipboard.string(forType: .string) == "hello there", "")
        await DictationTests.wait(3) { app.clipboard.string(forType: .string) == "old" }
        check("and then the old clipboard is back", app.clipboard.string(forType: .string) == "old", "")

        let elsewhere = App()
        elsewhere.front = 200
        let moved = await land(elsewhere)
        check("nothing is pasted into another app", moved == .moved && elsewhere.pressed.isEmpty && elsewhere.view.string.isEmpty && elsewhere.clipboard.string(forType: .string) == "hello there", moved.rawValue)
        for kind in [FieldKind.notText, .secure] {
            let button = App()
            button.kind = kind
            button.isPassword = kind == .secure
            let result = await land(button, bundleID: "com.apple.finder")
            check("nothing is pasted into \(kind == .secure ? "a password field" : "a list in the Finder")", result == .noField && button.pressed.isEmpty && button.clipboard.string(forType: .string) == "hello there", result.rawValue)
        }
        let dumb = App()
        dumb.kind = .unknown
        check("an app that says nothing is pasted into, as in 3.0", await land(dumb) == .read && dumb.view.string == "hello there", "")

        let closed = App()
        var refusing = closed.outlet
        refusing.mayControl = { _ in false }
        closed.delay = nil
        let calm = OutputService.patience
        OutputService.patience = 0.3
        let refused = await OutputService.land(in: .init(processID: 100), on: refusing, after: .putBack, text: { _ in "hello there" }).landing
        OutputService.patience = calm
        check("where macOS keeps Sotto out, the text is copied and that is said", refused == .notAllowed && closed.pressed == [.paste] && closed.clipboard.string(forType: .string) == "hello there", refused.rawValue)

        // Slow, deaf, and somebody faster. At the same time: each has a clipboard of its own.
        let patience = OutputService.patience
        OutputService.patience = 0.5
        let deaf = App()
        deaf.delay = nil
        old(deaf)
        let nothing = await land(deaf)
        check("not pasted is said when no app took it", nothing == .unread && nothing.needsPaste && deaf.clipboard.string(forType: .string) == "hello there", nothing.rawValue)
        let slow = App()
        slow.delay = 0.9
        var wasLate = false
        let first = await land(slow, late: { if $0 == .read { wasLate = true } })
        await DictationTests.wait(4) { wasLate }
        check("an app that takes it late is noticed", first == .unread && wasLate && slow.view.string == "hello there", first.rawValue)
        OutputService.patience = patience
        let manager = App()
        old(manager)
        let outlet = manager.outlet
        var nosy = outlet
        nosy.press = { key in
            // A clipboard history app that reads at once: the same read as the app's, so it counts as one.
            _ = manager.clipboard.string(forType: .string)
            return outlet.press(key)
        }
        let both = await OutputService.land(in: .init(processID: 100), on: nosy, after: .putBack, text: { _ in "hello there" }).landing
        check("a clipboard history app does not stop the paste", both.isPasted, both.rawValue)
        await DictationTests.wait(2) { manager.view.string == "hello there" }
        check("and the app gets the text", manager.view.string == "hello there", manager.view.string)

        var held = 6
        let waiting = App()
        let after = await land(waiting, held: {
            held -= 1
            return held > 0
        })
        check("the paste waits for the trigger", after == .read && held <= 0, "")
    }

    // MARK: A whole dictation

    private static func dictating(_ model: AppModel, _ check: SafetyTests.Check) async {
        let app = App("I think ")
        guard let desk = try? desk(model, app) else { return check("a dictation desk", false, "") }
        app.clipboard.setString("old", forType: .string)
        hears(desk, app, ["We should wait.", "Until Friday."])
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait { app.view.string == "I think we should wait." }
        check("a dictation fits the sentence", app.view.string == "I think we should wait.", app.view.string)
        let item = desk.store.items.first
        check("History keeps the text on its own", item?.deliveredText == "We should wait." && item?.pasted == true, item?.deliveredText ?? "none")
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait { app.view.string.hasSuffix("Friday.") }
        check("the next one gets its space", app.view.string == "I think we should wait. Until Friday.", app.view.string)
        await DictationTests.wait(3) { app.clipboard.string(forType: .string) == "old" }
        check("two in a row give back what was there before the first", app.clipboard.string(forType: .string) == "old", app.clipboard.string(forType: .string) ?? "nothing")
        let run = desk.store.items.first.flatMap { desk.store.runs[$0.id] }
        check("the numbers say how it landed", run?.landing == "read", run?.landing ?? "none")

        // Another app in front when the text is ready.
        app.began = 100
        app.front = 300
        hears(desk, app, ["Not for this one."])
        await desk.dictate()
        await desk.settle()
        var said = ""
        if case .notice(let message) = desk.controller.phase { said = message }
        check("the pill says that it was not pasted", said.contains("Something else is in front") && desk.store.items.first?.pasted == false && !app.view.string.contains("Not for"), said)
        (app.began, app.front) = (nil, 100)
    }

    // MARK: Finish and send

    private static func sending(_ model: AppModel, _ check: SafetyTests.Check) async {
        let app = App()
        guard let desk = try? desk(model, app, app: "com.example.chat") else { return check("a dictation desk", false, "") }
        func finish(_ text: String, _ how: () async -> Void) async -> [Keys.Press] {
            hears(desk, app, [text], app: "com.example.chat")
            app.pressed = []
            // Between two of them somebody typed or sent something.
            OwnPaste.forget()
            await how()
            await desk.settle()
            return app.pressed
        }
        let hold = await finish("On my way.") {
            desk.controller.hotkeyDown()
            await DictationTests.pause(0.4)
            desk.controller.finishAndSend()
            desk.controller.hotkeyUp()
        }
        check("finish and send pastes, then presses Return", hold == [.paste, .return] && desk.store.items.first.flatMap { desk.store.runs[$0.id]?.sent } == true, "\(hold)")
        let free = await finish("On my way.") {
            desk.controller.toggle()
            await DictationTests.pause(0.3)
            // Control and Option come first and already end it.
            desk.controller.hotkeyDown()
            await DictationTests.pause(0.05)
            desk.controller.finishAndSend()
            desk.controller.hotkeyUp()
        }
        check("also while hands-free, where the keys end it first", free == [.paste, .return], "\(free)")
        let plain = await finish("On my way.") { await desk.dictate() }
        check("a plain dictation sends nothing", plain == [.paste], "\(plain)")
        app.delay = nil
        let patience = OutputService.patience
        OutputService.patience = 0.3
        let lost = await finish("On my way.") {
            desk.controller.hotkeyDown()
            await DictationTests.pause(0.4)
            desk.controller.finishAndSend()
            desk.controller.hotkeyUp()
        }
        OutputService.patience = patience
        app.delay = 0.03
        check("Return is not pressed when the text did not arrive", lost == [.paste] && desk.store.items.first.flatMap { desk.store.runs[$0.id]?.sent } == false, "\(lost)")

        let settings = model.settings
        let text = "The tests are green. Send it."
        app.set("")
        let off = await finish(text) { await desk.dictate() }
        check("the send words are only words while the feature is off", off == [.paste] && app.view.string == text, app.view.string)
        settings.setOn(.cursorSendWords, true)
        app.set("")
        let unpicked = await finish(text) { await desk.dictate() }
        check("and in an app that was not picked", unpicked == [.paste] && app.view.string == text, app.view.string)
        settings[.sendWordsApps] = ["com.example.chat"]
        app.set("")
        let sent = await finish(text) { await desk.dictate() }
        let item = desk.store.items.first
        check("send it at the end sends, and is not pasted", sent == [.paste, .return] && app.view.string == "The tests are green.", app.view.string)
        check("the original still says it", item?.rawText == text && item?.deliveredText == "The tests are green.", item?.deliveredText ?? "none")
        settings.setOn(.cursorSendWords, false)
        settings.reset(.sendWordsApps)
    }

    // MARK: Learning

    private static func learning(_ model: AppModel, _ check: SafetyTests.Check) async {
        func watch(_ start: String, _ pasted: String, _ act: @escaping @MainActor (App) async -> Void) -> Task<EditWatcher.Outcome?, Never> {
            Task { @MainActor in
                let app = App(start + pasted)
                var focus = ContextReader.Focus(node: ViewNode(app.view), around: .init(kind: .text))
                focus.around.start = start.utf16.count
                guard let place = await PastedPlace.find(pasted, in: focus) else { return nil }
                let work = Task { @MainActor in await act(app) }
                let outcome = await EditWatcher.watch(place, seconds: 1.4, step: 0.05, hasFocus: { app.front == 100 })
                await work.value
                return outcome
            }
        }
        let pasted = "Tell keti the build is ready."
        // Each has a field of its own, so they can all run at once.
        let fixed = watch("Hi. ", pasted) { app in
            await DictationTests.pause(0.1)
            app.type("Kedi", over: "keti")
            await DictationTests.pause(0.4)
            app.front = 200
        }
        let sent = watch("", pasted) { app in
            await DictationTests.pause(0.1)
            app.type("Kedi", over: "keti")
            await DictationTests.pause(0.4)
            app.set("")
        }
        let cleared = watch("", pasted) { app in
            await DictationTests.pause(0.1)
            app.set("")
        }
        let around = watch("Hi. ", pasted) { app in
            await DictationTests.pause(0.1)
            app.type("Hello. ", over: "Hi. ")
        }
        let removed = watch("Hi. ", pasted) { app in
            await DictationTests.pause(0.1)
            app.type("", over: pasted)
        }
        let results = await (fixed.value, sent.value, cleared.value, around.value, removed.value)
        let kedi = [Corrections.Change(heard: "keti", wanted: "Kedi")]
        check("a fix in the field is seen", results.0?.changes == kedi, "\(String(describing: results.0))")
        check("also when the message is sent after it", results.1?.changes == kedi, "\(String(describing: results.1))")
        check("an emptied field teaches nothing", results.2 == .init(), "\(String(describing: results.2))")
        check("a change in front of the text is none of its business", results.3?.changes == [] && results.3?.edited == false, "\(String(describing: results.3))")
        check("taking the text out is noticed", results.4?.undone == true && results.4?.changes == [], "\(String(describing: results.4))")

        // The whole way, from the dictation to the Directory.
        let app = App("Hi. ")
        guard let desk = try? desk(model, app) else { return check("a dictation desk", false, "") }
        desk.store.saveTerms([VocabularyTerm(text: "Kedi")])
        hears(desk, app, [pasted, pasted])
        // Made once before, in another dictation.
        _ = desk.store.note([.init(heard: "keti", wanted: "Kedi")], in: "before", isEveryday: English.isEverydayWord)
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait { app.view.string.contains("keti") }
        await DictationTests.pause(0.4)
        app.type("Kedi", over: "keti")
        await DictationTests.pause(1)
        app.front = 200
        await DictationTests.wait(4) { !desk.store.learnedFixes.isEmpty }
        check("a fixed word lands in the Directory", desk.store.terms.first?.aliases == ["keti"], "\(desk.store.fixes.count) fixes")
        let id = desk.store.items.first?.id ?? ""
        let run = desk.store.runs[id]
        check("and is counted, without a word of it",
            run?.edited == true && run?.wordsFixed == 1 && run?.fieldReadable == true && !String(decoding: (try? JSONEncoder().encode(run)) ?? Data(), as: UTF8.self).lowercased().contains("kedi"), "\(String(describing: run?.wordsFixed))")
        app.front = 100
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait(3) { desk.store.runs[id]?.again == true }
        check("saying it again is counted for the first one", desk.store.runs[id]?.again == true && desk.store.runs[id]?.edited == true, "")
        app.front = 200
        await DictationTests.pause(0.4)
    }

    // MARK: Exactly what I said

    private static func swapping(_ model: AppModel, _ check: SafetyTests.Check) async {
        let app = App("Hi. ")
        guard let desk = try? desk(model, app) else { return check("a dictation desk", false, "") }
        LastPaste.now = nil
        desk.controller.swapLast()
        await DictationTests.wait { desk.controller.phase == .notice(LastPaste.Result.nothing.message) }
        check("there is nothing to swap at first", desk.controller.phase == .notice(LastPaste.Result.nothing.message), "\(desk.controller.phase)")
        hears(desk, app, ["um so the roof is uh done"])
        model.settings.cleanupEnabled = true
        desk.models.polish = .ready
        desk.controller.chain.steps[.cleanup] = { draft, _ in
            var draft = draft
            draft.cleaned = "The roof is done."
            return draft
        }
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait { app.view.string.hasSuffix("done.") }
        app.type("Hi. The roof is done. Bye.", over: "Hi. The roof is done.")
        func swap() async -> String {
            let before = app.view.string
            desk.controller.swapLast()
            await DictationTests.wait(3) { app.view.string != before && app.view.selectedRange().length == 0 }
            return app.view.string
        }
        let heard = await swap()
        check("the shortcut swaps the text for what was said", heard == "Hi. um so the roof is uh done Bye.", heard)
        await DictationTests.pause(0.1)
        let id = desk.store.items.first?.id ?? ""
        check("that is counted, and no edit of the owner", desk.store.runs[id]?.swappedToHeard == true && desk.store.runs[id]?.edited != true && desk.store.fixes.isEmpty, "")
        let back = await swap()
        check("a second press swaps back", back == "Hi. The roof is done. Bye.", back)
        check("History is not touched by it", desk.store.items.first?.deliveredText == "The roof is done.", "")

        // A terminal, and a field that cannot be written.
        await DictationTests.pause(0.5)
        var last = LastPaste.now
        for reason in ["terminal", "unreadable"] {
            guard let now = last else { return check("a last paste", false, "") }
            LastPaste.now = LastPaste(
                id: now.id, target: .init(processID: 100, bundleID: reason == "terminal" ? "com.apple.Terminal" : "com.example.editor"), landed: now.landed, text: now.text, heard: now.heard)
            app.field = reason == "terminal" ? nil : CursorTests.FakeNode("AXWebArea")
            app.pressed = []
            let result = await LastPaste.swap(settings: model.settings, isHeld: { false }, on: app.outlet)
            check("in \(reason == "terminal" ? "a terminal" : "an unreadable field") it is only copied, and says so",
                result == .copied(toHeard: true) && app.pressed.isEmpty && app.clipboard.string(forType: .string) == "um so the roof is uh done" && app.view.string == back, "\(result)")
        }
        app.field = nil
        last?.at = Date().addingTimeInterval(-70)
        LastPaste.now = last
        check("after a minute it is over", await LastPaste.swap(settings: model.settings, isHeld: { false }, on: app.outlet) == .nothing, "")
        model.settings.cleanupEnabled = false
    }

    // MARK: Shortcuts

    private static func shortcuts(_ model: AppModel, _ check: SafetyTests.Check) async {
        let app = App()
        guard let desk = try? desk(model, app) else { return check("a dictation desk", false, "") }
        hears(desk, app, ["pasted before", "one more", "still here", "and here"])
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait(3) { desk.controller.phase == .idle }
        let keys = ModifierHotkey(controller: desk.controller, settings: model.settings, permissions: model.permissions, listens: false)
        // Control and Option on the left side, as macOS reports them.
        let held = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags([.control, .option]).rawValue | 0x0001 | 0x0020)
        func down() { keys.handle(type: .flagsChanged, flags: held) }
        func up() { keys.handle(type: .flagsChanged, flags: []) }
        let own: [(String, Int, () -> Void)] = [("Paste Last", 9, { desk.controller.pasteLast() }), ("swap", 6, { desk.controller.swapLast() })]
        for (name, key, press) in own {
            for monitorFirst in [true, false] {
                app.pressed = []
                LastPaste.now?.at = Date()
                down()
                let began = desk.controller.isRecording
                await DictationTests.pause(0.05)
                if monitorFirst {
                    keys.handle(type: .keyDown, flags: held, key: key)
                    press()
                } else {
                    press()
                    keys.handle(type: .keyDown, flags: held, key: key)
                }
                let dropped = !desk.controller.isRecording
                up()
                if name == "Paste Last" {
                    await DictationTests.wait(3) { app.pressed == [.paste] }
                    check("\(name) wins, \(monitorFirst ? "key first" : "shortcut first")", began && dropped && app.pressed == [.paste], "\(app.pressed)")
                } else {
                    await DictationTests.wait(3) { desk.controller.phase != .idle }
                    check("\(name) wins, \(monitorFirst ? "key first" : "shortcut first")", began && dropped && desk.controller.phase == .notice(LastPaste.Result.same.message), "\(desk.controller.phase)")
                }
                await DictationTests.wait(4) { desk.controller.phase == .idle }
            }
        }
        check("no recording is left from it", desk.store.items.count == 1, "\(desk.store.items.count)")

        // The other trigger, and the one that finishes, keep what is being said.
        for (name, key, press) in [("Control-Option-Space", 49, { desk.controller.hotkeyDown() }), ("Control-Option-Return", 36, { desk.controller.finishAndSend() })] {
            for monitorFirst in [true, false] {
                let count = desk.store.items.count
                down()
                let id = desk.controller.recordingID
                await DictationTests.pause(0.4)
                if monitorFirst {
                    keys.handle(type: .keyDown, flags: held, key: key)
                    press()
                } else {
                    press()
                    keys.handle(type: .keyDown, flags: held, key: key)
                }
                await DictationTests.pause(0.05)
                up()
                // Space is a trigger of its own and comes up too.
                if key == 49 { desk.controller.hotkeyUp() }
                await desk.settle()
                check("\(name) keeps the dictation, \(monitorFirst ? "key first" : "shortcut first")", id != nil && desk.store.items.count == count + 1 && desk.store.items.first?.id == id && desk.store.items.first?.status == .done || desk.store.items.first?.error == "No speech detected" && desk.store.items.first?.id == id, "\(desk.store.items.count - count)")
            }
        }
        // Somebody else's shortcut still drops it.
        let count = desk.store.items.count
        down()
        keys.handle(type: .keyDown, flags: held, key: 123)
        up()
        check("another app's shortcut still drops the recording", !desk.controller.isRecording && desk.store.items.count == count, "")
        await DictationTests.wait(3) { desk.controller.phase == .idle }
    }

    // MARK: Off

    /// With the switches off, the text goes out the way 3.0 sent it.
    private static func switchedOff(_ model: AppModel, _ check: SafetyTests.Check) async {
        let app = App("I think ")
        guard let desk = try? DictationTests.Desk(model) else { return check("a dictation desk", false, "") }
        OutputService.outlet.landing = app.outlet
        let settings = model.settings
        let on = Feature.cursorFeatures.filter(settings.isOn)
        Feature.cursorFeatures.forEach { settings.setOn($0, false) }
        defer { Feature.cursorFeatures.forEach { settings.setOn($0, on.contains($0)) } }
        desk.hears(["We should wait. Send it."])
        await desk.dictate()
        await desk.settle()
        let run = desk.store.items.first.flatMap { desk.store.runs[$0.id] }
        check("switched off, a dictation goes out as in 3.0",
            desk.pasted.map(\.text) == ["We should wait. Send it."] && desk.clipboard == "We should wait. Send it." && app.pressed.isEmpty && app.looks == 0
                && run?.landing == nil && desk.controller.phase == .done("Pasted"), "\(desk.pasted.map(\.text)), \(app.looks) looks")
    }
}
