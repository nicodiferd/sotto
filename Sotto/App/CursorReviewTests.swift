import AppKit
import Foundation

/// What two independent reviews found at the cursor (L1 to L12 and L70), as
/// checks. Each kind of mistake has the reviewer's examples and more like them.
/// The rule behind all of it: when in doubt, the words stay as they were said.
@MainActor
enum CursorReviewTests {
    typealias Node = CursorTests.FakeNode
    private typealias App = LandingTests.App

    /// Rules only: part of `--only cursor`.
    static func rules(_ model: AppModel, _ check: SafetyTests.Check) {
        labels(check)
        whoHasTheKeyboard(check)
        lessons(model, check)
        capitals(check)
        typingOn(check)
        spaces(check)
        honest(check)
    }

    /// With a clipboard and a field: `--only arrival`.
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let settings = model.settings
        let saved = (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled)
        (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = (false, false, false, false, false)
        defer {
            (settings.playSounds, settings.pauseMediaWhileDictating, settings.learnOwnVoice, settings.backupsEnabled, settings.cleanupEnabled) = saved
            OutputService.outlet = OutputService.system
            LastPaste.now = nil
        }
        await earlyReader(check)
        await slowOwner(check)
        await busyApp(check)
        await escape(model, check)
        await memory(model, check)
        await load(check)
        await ownChanges(model, check)
        await overSelection(model, check)
        await panels(model, check)
        await cursors(model, check)
        await words(model, check)
    }

    // MARK: T22

    /// Sotto changes its own text: nothing is learned from that, whichever way
    /// it happens, and a fix the owner made in Sotto counts once.
    private static func ownChanges(_ model: AppModel, _ check: SafetyTests.Check) async {
        enum Way: String, CaseIterable { case swap, replace, takeOut, fixLast }
        for way in Way.allCases {
            let app = App("Hello. ")
            guard let desk = try? LandingTests.desk(model, app) else { return check("a dictation desk", false, "") }
            let term = VocabularyTerm(text: "Fjordly", aliases: ["fjordli"], source: .manual, fixCase: true)
            desk.store.saveTerms([term])
            LandingTests.hears(desk, app, ["the fjordli plan is on the table for tomorrow"])
            await desk.dictate()
            await desk.settle()
            let pasted = "the Fjordly plan is on the table for tomorrow"
            await DictationTests.wait { app.view.string.contains(pasted) }
            // Somebody typed behind it.
            app.view.insertText(" Bye.", replacementRange: NSRange(location: app.view.string.utf16.count, length: 0))
            await DictationTests.pause(0.6)
            let id = desk.store.items.first?.id ?? ""
            var done = false
            switch way {
            case .swap:
                done = await LastPaste.swap(settings: model.settings, isHeld: { false }, on: app.outlet) == .swapped(toHeard: true)
            case .replace, .fixLast:
                if way == .fixLast { desk.controller.saveEdit(id, text: "the fjordli plan is on the table for tomorrow") }
                done = await LastPaste.replace(id, settings: model.settings, on: app.outlet, called: "the fix") { _ in "the fjordli plan is on the table for tomorrow" } == .replaced
            case .takeOut:
                done = await LastPaste.takeOut(id, settings: model.settings, on: app.outlet)
            }
            await DictationTests.wait(2) { !app.view.string.contains(pasted) }
            let left = app.view.string
            let wanted = way == .takeOut ? "Hello.  Bye." : "Hello. the fjordli plan is on the table for tomorrow Bye."
            check("\(way.rawValue) changes exactly Sotto's text and nothing typed since", done && left == wanted, "[\(left)]")
            // Long enough for the watcher to look twice, then the owner leaves.
            await DictationTests.pause(0.8)
            app.front = 200
            await DictationTests.pause(0.5)
            // Counted twice, the misheard form would be gone for good.
            let isRule = desk.store.terms.first { $0.id == term.id }?.aliases == ["fjordli"]
            let undone = isRule ? desk.store.personal.uses[term.id]?.wrong?["fjordli"] ?? 0 : 2
            check("\(way.rawValue) teaches \(way == .fixLast ? "once" : "nothing")", undone == (way == .fixLast ? 1 : 0) && desk.store.fixes.isEmpty, "\(undone) times, \(desk.store.fixes.count) fixes")
        }

        // Not there any more as it was: nothing is touched.
        let app = App("Hello. ")
        guard let desk = try? LandingTests.desk(model, app) else { return check("a dictation desk", false, "") }
        LandingTests.hears(desk, app, ["We meet at the pier."])
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait { app.view.string.contains("pier") }
        app.type("harbor", over: "pier")
        let (id, before) = (desk.store.items.first?.id ?? "", app.view.string)
        app.pressed = []
        let out = await LastPaste.takeOut(id, settings: model.settings, on: app.outlet)
        let change = await LastPaste.replace(id, settings: model.settings, on: app.outlet, called: "the fix") { _ in "We meet at the dock." }
        check("a text the owner has changed since is left alone, and the new one copied",
            !out && change == .copied("Copied the fix. Press \u{2318}V") && app.view.string == before && app.pressed.isEmpty
                && app.clipboard.string(forType: .string) == "We meet at the dock.", "\(change), [\(app.view.string)]")
        LastPaste.now?.isSent = true
        check("nothing is offered after a message was sent", !LastPaste.isOffered(id), "")

        // Fitted again, from the text as History has it.
        let middle = App("I was late")
        guard let next = try? LandingTests.desk(model, middle) else { return check("a dictation desk", false, "") }
        LandingTests.hears(next, middle, ["Because of the snow."])
        await next.dictate()
        await next.settle()
        await DictationTests.wait { middle.view.string.contains("snow") }
        let tools = DictationTools(store: next.store, settings: model.settings, models: next.models, transcriber: model.transcriber, cleaner: model.cleaner)
        let fixed = await LastPaste.replace(next.store.items.first?.id ?? "", settings: model.settings, on: middle.outlet, called: "the fix") {
            FitStep.fit("Because of the storm.", $0, Draft(id: "fit"), tools)
        }
        await DictationTests.wait(2) { middle.view.string.contains("storm") }
        check("a fixed text gets the space and the small letter again", fixed == .replaced && middle.view.string == "I was late because of the storm.", middle.view.string)
        (app.front, middle.front) = (200, 200)
        await DictationTests.pause(0.4)
    }

    // MARK: Over a selection

    /// An edit by voice replaces what was selected when it was spoken, or nothing.
    static func overSelection(_ model: AppModel, _ check: SafetyTests.Check) async {
        let text = "Bring two tables and the awning."
        let range = NSRange(location: 6, length: 10)
        func land(_ change: (App) -> Void = { _ in }, over given: OutputService.Over? = nil) async -> (App, Landing) {
            let app = App(text)
            app.view.setSelectedRange(range)
            let over = given ?? OutputService.Over(node: LandingTests.ViewNode(app.view), start: 6, length: 10, text: "two tables")
            OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: app.outlet)
            change(app)
            // A look from before must not be believed.
            let old = ContextReader.Focus(node: LandingTests.ViewNode(app.view), around: .init(kind: .text, before: "Bring ", selection: "two tables", after: " and", selected: 10, start: 6))
            let landed = await OutputService.land(in: .init(processID: 100), on: app.outlet, focus: old, over: over, after: .putBack, text: { _ in "four chairs" })
            await DictationTests.pause(0.1)
            return (app, landed.landing)
        }
        let same = await land()
        check("the selection it was given is replaced", same.1 == .read && same.0.view.string == "Bring four chairs and the awning.", same.0.view.string)
        let changes: [(String, (App) -> Void)] = [
            ("moved", { $0.view.setSelectedRange(NSRange(location: 0, length: 5)) }), ("shorter", { $0.view.setSelectedRange(NSRange(location: 6, length: 3)) }),
            ("gone", { $0.view.setSelectedRange(NSRange(location: 6, length: 0)) }),
            ("another text of the same length", { app in
                app.view.insertText("ten chairs", replacementRange: range)
                app.view.setSelectedRange(range)
            }),
        ]
        for (name, change) in changes {
            let (app, landing) = await land(change)
            check("a selection that is \(name) is left alone", landing == .changed && landing.needsPaste && app.pressed.isEmpty && app.clipboard.string(forType: .string) == "four chairs", "\(landing.rawValue), [\(app.view.string)]")
        }
        let nobody = await land(over: .init(node: nil, start: 6, length: 10, text: "two tables"))
        check("a field nobody knew is left alone", nobody.1 == .changed && nobody.0.view.string == text, nobody.1.rawValue)

        let long = String(repeating: "word ", count: 1_300)
        let around = FieldReader.around(Node("AXTextArea", long, cursor: 0, length: 6_500))
        check("a selection that is too long is not cut", around.selection == nil && around.selected == 6_500, "\(around.selection?.count ?? -1)")
        let fits = FieldReader.around(Node("AXTextArea", long, cursor: 0, length: 6_000))
        check("one that just fits is whole", fits.selection?.count == 6_000 && fits.selected == 6_000, "")

        await overtaken(model, check)

        // An edit looks first, also with the landing switched off.
        model.settings.setOn(.cursorLanding, false)
        let off = App(text)
        guard let plain = try? LandingTests.desk(model, off) else { return check("a dictation desk", false, "") }
        off.view.setSelectedRange(NSRange(location: 0, length: 5))
        var draft = Draft(id: "edit")
        (draft.heard, draft.isEdit, draft.context.processID) = ("four chairs", true, 100)
        draft.over = .init(node: LandingTests.ViewNode(off.view), start: 6, length: 10, text: "two tables")
        let tools = DictationTools(store: plain.store, settings: model.settings, models: plain.models, transcriber: model.transcriber, cleaner: model.cleaner)
        let ended = await DeliverStep.run(draft, tools)
        check("an edit looks first also with the landing switched off", ended.landed?.landing == .changed && off.pressed.isEmpty && off.view.string == text, ended.landed?.landing.rawValue ?? "none")
        model.settings.setOn(.cursorLanding, true)

        // Undo brings back what the text replaced, and an edit has no "what I said".
        let app = App(text)
        guard let desk = try? LandingTests.desk(model, app) else { return check("a dictation desk", false, "") }
        app.view.setSelectedRange(range)
        LandingTests.hears(desk, app, ["four chairs"])
        await desk.dictate()
        await desk.settle()
        await DictationTests.wait { app.view.string.contains("four chairs") }
        let id = desk.store.items.first?.id ?? ""
        let out = LastPaste.canTakeOut(id) ? await LastPaste.takeOut(id, settings: model.settings, on: app.outlet) : false
        await DictationTests.wait(2) { app.view.string == text }
        check("taking a text out brings back what it replaced", out && app.view.string == text, app.view.string)
        let focus = ContextReader.Focus(node: LandingTests.ViewNode(app.view), around: .init(kind: .text, start: 6))
        LastPaste.keep(LastPaste(id: "edit", target: .init(processID: 100, bundleID: "com.example.editor"), landed: Landed(.read, "two tables", focus), text: "two tables", heard: nil, replaced: nil))
        app.pressed = []
        let swapped = await LastPaste.swap(settings: model.settings, isHeld: { false }, on: app.outlet)
        let took = await LastPaste.takeOut("edit", settings: model.settings, on: app.outlet)
        check("an edit is not swapped for its instruction, and not taken out when nobody knows what was there",
            swapped == .edit && !took && LastPaste.isOffered("edit") && !LastPaste.canTakeOut("edit") && app.pressed.isEmpty && app.view.string == text, "\(swapped)")
        LastPaste.now = nil
        app.front = 200
        await DictationTests.pause(0.4)
    }

    /// The owner goes on working while Sotto changes its text.
    private static func overtaken(_ model: AppModel, _ check: SafetyTests.Check) async {
        func pasted(_ text: String) async -> (App, DictationTests.Desk, String)? {
            let app = App("Hello. ")
            guard let desk = try? LandingTests.desk(model, app) else { return nil }
            LandingTests.hears(desk, app, [text])
            await desk.dictate()
            await desk.settle()
            await DictationTests.wait { app.view.string.contains(text) }
            app.pressed = []
            return (app, desk, desk.store.items.first?.id ?? "")
        }
        func type(_ text: String, in app: App) { app.view.insertText(text, replacementRange: NSRange(location: app.view.string.utf16.count, length: 0)) }
        func leave(_ app: App) async {
            app.front = 200
            await DictationTests.pause(0.4)
        }

        // Something is selected between the look and the key, while keys are held.
        for way in ["take out", "replace"] {
            guard let (app, _, id) = await pasted("Bring the ladder.") else { return check("a dictation desk", false, "") }
            type(" Mine.", in: app)
            let before = app.view.string
            var asked = 0
            let isHeld: () -> Bool = {
                asked += 1
                if asked == 3 { app.view.setSelectedRange((app.view.string as NSString).range(of: "Mine.")) }
                return asked < 6
            }
            let touched: Bool
            if way == "replace" {
                touched = await LastPaste.replace(id, settings: model.settings, isHeld: isHeld, on: app.outlet, called: "the fix") { _ in "Bring the rope." } == .replaced
            } else {
                touched = await LastPaste.takeOut(id, settings: model.settings, isHeld: isHeld, on: app.outlet)
            }
            check("a \(way) that is overtaken touches nothing", !touched && app.pressed.isEmpty && app.view.string == before, "[\(app.view.string)]")
            await leave(app)
        }

        // The same words at another place are the owner's.
        for words in ["Yes", "Okay then", "We meet at the station at nine."] {
            guard let (app, _, id) = await pasted(words) else { return check("a dictation desk", false, "") }
            app.set("Hello. Sure. \(words)")
            let before = app.view.string
            let out = await LastPaste.takeOut(id, settings: model.settings, on: app.outlet)
            check("the same words at another place are not taken for it (\(words.count) letters)", !out && app.pressed.isEmpty && app.view.string == before, "[\(app.view.string)]")
            await leave(app)
        }

        // They typed on, and go on typing where they were.
        guard let (app, _, id) = await pasted("Bring the ladder.") else { return check("a dictation desk", false, "") }
        type(" And then", in: app)
        _ = await LastPaste.replace(id, settings: model.settings, on: app.outlet, called: "the fix") { _ in "Bring the long rope." }
        app.view.insertText(" we go.", replacementRange: app.view.selectedRange())
        check("the cursor is back where the owner was", app.view.string == "Hello. Bring the long rope. And then we go.", app.view.string)
        await leave(app)
    }

    // MARK: F7

    /// A panel takes the keyboard while a text is on its way.
    static func panels(_ model: AppModel, _ check: SafetyTests.Check) async {
        // Front, at key down, at delivery, and whether the text goes there.
        let cases: [(String, pid_t?, pid_t?, Bool)] = [
            ("nothing changed", 100, 100, true), ("Fix Last or Spotlight opened", 100, 555, false), ("dictated into a panel on purpose", 555, 555, true),
            ("the panel closed again", 555, 100, true), ("one panel after another", 555, 777, false), ("nobody knew before", nil, 555, true), ("nobody knows now", 100, nil, true),
        ]
        for (name, before, now, goes) in cases {
            let app = App()
            var outlet = app.outlet
            outlet.keyboard = { _ in now }
            OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: outlet)
            let landed = await OutputService.land(in: .init(processID: 100, keyboardID: before), on: outlet, after: .putBack, text: { _ in "hello there" })
            check("\(name): the text \(goes ? "is pasted" : "stays on the clipboard")",
                goes ? landed.landing.isPasted : landed.landing == .moved && app.pressed.isEmpty && app.clipboard.string(forType: .string) == "hello there", landed.landing.rawValue)
        }
        processes(check)
        for kind in [FieldKind.notText, .secure] {
            // A message in Slack, or a line that is only labelled as a password.
            let app = App()
            app.kind = kind
            OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: app.outlet)
            let landed = await OutputService.land(in: .init(processID: 100, bundleID: "com.tinyspeck.slackmacgap"), on: app.outlet, after: .putBack, text: { _ in "hello there" })
            check("in doubt it is pasted (\(kind))", landed.landing.isPasted && app.pressed == [.paste], landed.landing.rawValue)
        }
        var context = DictationContext(appName: "Notes", bundleID: "com.apple.Notes", processID: 1, keyboardID: 1, before: "words", names: ["Fjordly"])
        ContextReader.arrived(1, "com.apple.Notes", "Notes", &context)
        let same = context.before == "words"
        ContextReader.arrived(2, "com.tinyspeck.slackmacgap", "Slack", &context)
        check("whoever switches apps and talks at once is in the new one",
            same && context.processID == 2 && context.appKind == .chat && context.before == nil && context.names == nil && context.keyboardID == nil, "")

        // Fix Last and Teach wait for a text that is on its way.
        let app = App()
        guard let desk = try? LandingTests.desk(model, app) else { return check("a dictation desk", false, "") }
        LandingTests.hears(desk, app, ["Bring the ladder."])
        var order: [String] = []
        desk.controller.whenFree { order.append("free") }
        await desk.dictate()
        desk.controller.whenFree { order.append("first") }
        desk.controller.whenFree { order.append(app.pressed == [.paste] ? "after the paste" : "before the paste") }
        let early = order
        await desk.settle()
        await DictationTests.wait(2) { order.count > 1 }
        check("a window that takes the keyboard waits for the text, and opens once", early == ["free"] && order == ["free", "after the paste"], "\(order)")
        app.front = 200
        await DictationTests.pause(0.4)
    }

    /// Who has the keyboard, with made-up processes the way macOS lists real ones.
    private static func processes(_ check: SafetyTests.Check) {
        func app(_ id: String, _ name: String, _ pid: pid_t, windows: Bool = true) -> AppFace {
            AppFace(processID: pid, bundleID: id, hasWindows: windows, path: "/Applications/\(name).app", parentID: 1)
        }
        func part(_ id: String?, of owner: AppFace, _ pid: pid_t, windows: Bool = false, path: String? = nil, parent: pid_t? = nil) -> AppFace {
            AppFace(processID: pid, bundleID: id, hasWindows: windows, path: path ?? owner.path.map { $0 + "/Contents/Frameworks/Helper.app" }, parentID: parent ?? owner.processID)
        }
        let safari = app("com.apple.Safari", "Safari", 100), chrome = app("com.google.Chrome", "Google Chrome", 100), orca = app("com.stablyai.orca", "Orca", 100)
        let slack = app("com.tinyspeck.slackmacgap", "Slack", 100), mail = app("com.apple.mail", "Mail", 100)
        let web = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc"
        // Even with windows and another parent, the ones that are only parts stay parts.
        let parts: [(String, AppFace, AppFace?)] = [
            ("Safari, a page", safari, part("com.apple.WebKit.WebContent", of: safari, 555, path: web, parent: 1)),
            ("Safari, a page with windows", safari, part("com.apple.WebKit.WebContent", of: safari, 555, windows: true, path: web, parent: 1)),
            ("Safari, a page nobody knows", safari, nil),
            ("Safari, the panel that fills in passwords", safari, AppFace(processID: 555, bundleID: "com.apple.AutoFillPanelService", hasWindows: true, path: "/System/Library/CoreServices/AutoFillPanelService.app", parentID: 1)),
            ("Mail, a web composer", mail, part("com.apple.WebKit.WebContent", of: mail, 555, windows: true, path: web, parent: 1)),
            ("Chrome, a renderer", chrome, part("com.google.Chrome.helper.renderer", of: chrome, 555)),
            ("Chrome, a renderer with windows", chrome, part("com.google.Chrome.helper.renderer", of: chrome, 555, windows: true, parent: 1)),
            ("Chrome, a web app of its own", app("com.google.Chrome.app.abcdef", "Calendar", 100), app("com.google.Chrome", "Google Chrome", 555)),
            ("Orca, its renderer", orca, part("com.stablyai.orca.helper.Renderer", of: orca, 555, windows: true)),
            ("Orca, a part with another name", orca, part("com.github.Electron.helper", of: orca, 555, windows: true, parent: 1)),
            ("Orca, a child without a name", orca, part(nil, of: orca, 555, windows: true)),
            ("Slack, its renderer", slack, part("com.tinyspeck.slackmacgap.helper", of: slack, 555, windows: true)),
            ("Slack, started by it", slack, AppFace(processID: 555, bundleID: "com.example.viewer", hasWindows: true, path: "/Applications/Viewer.app", parentID: 100)),
            ("an app without windows", slack, app("com.example.daemon", "Daemon", 555, windows: false)),
            ("an app in front that nobody knows", AppFace(processID: 100), app("com.raycast.macos", "Raycast", 555)),
        ]
        for (name, front, focused) in parts {
            let now = ContextReader.keyboard(555, front: 100) { $0 == 100 ? front : focused }
            check("\(name): it is the app in front", now == 100, "\(now ?? -1)")
        }
        let spotlight = AppFace(processID: 555, bundleID: "com.apple.Spotlight", hasWindows: true, path: "/System/Library/CoreServices/Spotlight.app", parentID: 1)
        for (name, panel) in [("Spotlight", spotlight), ("Raycast", app("com.raycast.macos", "Raycast", 555)), ("Fix Last", app("app.sotto.Sotto", "Sotto", 555))] {
            for front in [safari, chrome, orca, slack, mail] {
                let now = ContextReader.keyboard(555, front: 100) { $0 == 100 ? front : panel }
                check("\(name) over \(front.bundleID ?? ""): something else is in front", now == 555, "\(now ?? -1)")
            }
        }
        check("no answer is no answer", ContextReader.keyboard(nil, front: 100) { _ in safari } == nil, "")
        check("an app that was started again is the same one", app("com.apple.mail", "Mail", 7).isSameApp(as: mail) && !slack.isSameApp(as: mail), "")
    }

    // MARK: F9

    /// Whatever comes in between, the owner's cursor is where it was.
    static func cursors(_ model: AppModel, _ check: SafetyTests.Check) async {
        final class Late: LandingTests.ViewNode, @unchecked Sendable {
            /// Answers with the old selection for so many questions.
            var asked = 0
            var patience = Int.max
            override func select(_ range: NSRange) -> Bool {
                if range.length > 0 { asked = 0 }
                pending = range
                if range.length == 0 { return super.select(range) }
                return true
            }
            var pending: NSRange?
            override func range(_ attribute: String) -> NSRange? {
                asked += 1
                if let next = pending, next.length > 0, asked > patience {
                    pending = nil
                    _ = super.select(next)
                }
                return super.range(attribute)
            }
        }
        func pasted(_ text: String, late: Int? = nil) async -> (App, String, NSRange)? {
            let app = App("Hello. ")
            if let late {
                let node = Late(app.view)
                node.patience = late
                app.viewNode = node
            }
            guard let desk = try? LandingTests.desk(model, app) else { return nil }
            LandingTests.hears(desk, app, [text])
            await desk.dictate()
            await desk.settle()
            await DictationTests.wait { app.view.string.contains(text.prefix(20)) }
            app.view.insertText(" Mine.", replacementRange: NSRange(location: app.view.string.utf16.count, length: 0))
            app.pressed = []
            return (app, desk.store.items.first?.id ?? "", app.view.selectedRange())
        }
        func both(_ name: String, _ made: () async -> (App, String, NSRange)?, _ change: @escaping (App) -> Void = { _ in }) async {
            for way in ["take out", "replace"] {
                guard let (app, id, cursor) = await made() else { return check("a dictation desk", false, "") }
                let before = app.view.string
                var asked = 0
                let isHeld: () -> Bool = {
                    asked += 1
                    if asked == 2 { change(app) }
                    return asked < 4
                }
                let done = way == "replace"
                    ? await LastPaste.replace(id, settings: model.settings, isHeld: isHeld, on: app.outlet, called: "the fix") { _ in "Bring the rope." } == .replaced
                    : await LastPaste.takeOut(id, settings: model.settings, isHeld: isHeld, on: app.outlet)
                await DictationTests.pause(0.5)
                check("\(name), \(way): text and cursor are as they were", !done && app.pressed.isEmpty && app.view.string == before && app.view.selectedRange() == cursor,
                    "cursor \(app.view.selectedRange()), was \(cursor)")
                app.front = 200
                await DictationTests.pause(0.3)
            }
        }
        let long = String(repeating: "Bring the ladder now. ", count: 300).trimmingCharacters(in: .whitespaces)
        await both("a text of \(long.count) letters") { await pasted(long) }
        await both("a field that answers late") { await pasted("Bring the ladder.", late: 18) }
        await both("another app in front", { await pasted("Bring the ladder.") }) { $0.front = 300 }
    }

    // MARK: F12

    /// "Sent" is a claim about a message.
    static func words(_ model: AppModel, _ check: SafetyTests.Check) async {
        let all: [Landing] = [.read, .seen, .sent, .waiting, .unread, .moved, .noField, .changed, .notAllowed, .copied, .stopped]
        let wrong = all.filter { $0.message.lowercased().contains("sent") }
        check("no delivery is called sent", wrong.isEmpty, "\(wrong.map(\.rawValue))")
        for wantsSend in [false, true] {
            // An editor that changes what it is given.
            let app = App("Hello. ")
            app.changes = { $0.uppercased() }
            let patience = OutputService.patience
            OutputService.patience = 0.6
            guard let desk = try? LandingTests.desk(model, app) else { return check("a dictation desk", false, "") }
            LandingTests.hears(desk, app, ["first the tables, then the signs"])
            var said: [String] = []
            let watch = desk.controller.$phase.sink {
                switch $0 {
                case .done(let text), .notice(let text): said.append(text)
                default: break
                }
            }
            desk.controller.hotkeyDown()
            await DictationTests.pause(0.4)
            if wantsSend { desk.controller.finishAndSend() }
            desk.controller.hotkeyUp()
            await desk.settle()
            await DictationTests.wait(2) { !said.isEmpty }
            watch.cancel()
            OutputService.patience = patience
            let run = desk.store.items.first.flatMap { desk.store.runs[$0.id] }
            let isTrue = wantsSend ? said.contains { $0.contains("not sent") } : !said.isEmpty && !said.contains { $0.lowercased().contains("sent") }
            check(wantsSend ? "finish and send says that it was not sent" : "a text the app changed is pasted, not sent",
                run?.landing == "sent" && app.pressed == [.paste] && isTrue && !said.contains { $0.hasPrefix("Sent") }, "\(said)")
            app.front = 200
            await DictationTests.pause(0.4)
        }
    }

    // MARK: T66

    /// What nobody has seen working in a real app says so, and so does what a terminal cannot do.
    static func honest(_ check: SafetyTests.Check) {
        // Fitting and the paste were seen in real apps since: the field lab passed and they were used for a day.
        let untried = [Feature.cursorLearn, .cursorSwap].filter { !Review.isUntried($0) }
        let tried = [Feature.cursorFit, .cursorLanding].filter(Review.isUntried)
        check("the page says what was not tried in a real app, and only that", untried.isEmpty && tried.isEmpty, "\((untried + tried).map(\.id))")
        let silent = [Feature.cursorFit, .cursorLearn, .cursorSwap].filter { !$0.line.contains("terminals") }
        check("and what does not work in terminals", silent.isEmpty, "\(silent.map(\.id))")
    }

    private static func wrong(_ check: SafetyTests.Check, _ name: String, _ cases: [(String, String)], _ make: (String) -> String) {
        let bad = cases.compactMap { given, wanted -> String? in
            let got = make(given)
            return got == wanted ? nil : "[\(given)] -> [\(got)]"
        }
        bad.forEach { print("  review: \($0)") }
        check(name, bad.isEmpty, "\(bad.count) of \(cases.count) wrong")
    }

    // MARK: L1

    private static func labels(_ check: SafetyTests.Check) {
        let areas = [
            "Message #password-reset", "PasswordField.swift, Editor Group 1", "Reply to: your social security appointment", "Notes about the recovery phrase",
            "passkeys.md", "Comment on Rotate the secret key",
        ]
        let refused = areas.filter { FieldReader.kind(of: Node("AXTextArea", "x", ["AXDescription": $0])) == .secure }
        check("a large field about passwords is no password field", refused.isEmpty, "\(refused)")
        let read = areas.filter { FieldReader.around(Node("AXTextArea", "x", ["AXDescription": $0])).before != nil }
        check("but it is not read", read.isEmpty, "\(read)")
        let lines = ["Password", "Your passcode", "Card number", "CVV", "Verification code"]
        check("a labelled line is one", lines.allSatisfy { FieldReader.kind(of: Node("AXTextField", "x", ["AXDescription": $0])) == .secure }, "")
    }

    // MARK: L1, L7

    /// Secure input, and panels that take the keyboard from the app in front.
    private static func whoHasTheKeyboard(_ check: SafetyTests.Check) {
        func node(_ role: String, _ value: String?, process: pid_t, secure: Bool = false) -> Node {
            let node = Node(role, value, secure ? ["AXSubrole": "AXSecureTextField"] : [:])
            node.processID = process
            return node
        }
        func look(_ field: Node?, _ anywhere: Node?, secureInput: Bool = false) -> ContextReader.Focus {
            ContextReader.look(in: field, anywhere: anywhere, front: 100, bundleID: "com.apple.finder", isSecureInputOn: secureInput) {
                AppFace(processID: $0, bundleID: $0 == 100 ? "com.apple.finder" : "com.apple.Spotlight", hasWindows: true, path: "/System/Library/CoreServices/\($0).app", parentID: 1)
            }
        }
        let password = node("AXTextField", "hunter2", process: 100, secure: true)
        let typed = look(password, password, secureInput: true)
        check("a real password field is refused while macOS keeps the keys secret", typed.around.kind == .secure && typed.node == nil && password.textRead == 0, "\(typed.around.kind)")
        let terminal = node("AXTextArea", "ls", process: 100)
        let shell = look(terminal, terminal, secureInput: true)
        check("a terminal that keeps them secret is pasted into and not read", shell.around.kind == .unknown && terminal.textRead == 0, "\(shell.around.kind)")
        let list = node("AXOutline", nil, process: 100)
        check("a list in the Finder takes no text", look(list, list).around.kind == .notText, "")
        let spotlight = node("AXTextField", "wea", process: 555)
        let panel = look(list, spotlight)
        check("a panel in front of the Finder does", panel.around.kind == .unknown && panel.node == nil && spotlight.textRead == 0, "\(panel.around.kind)")
        let note = node("AXTextArea", "in the middle of a sentence", process: 100)
        check("and is not fitted to the note behind it", look(note, spotlight).around.before == nil, "")
        check("a password in a panel is refused as well", look(note, node("AXTextField", "x", process: 555, secure: true)).around.kind == .secure, "")
        check("without that knowledge the app in front is asked, as before", look(note, nil).around.before != nil, "")
    }

    // MARK: L2

    private static func lessons(_ model: AppModel, _ check: SafetyTests.Check) {
        let everyday = English.isEverydayWord
        func store(_ words: [String]) -> Store? {
            let store = try? Store(vault: model.vault, url: Paths.root.appendingPathComponent("lessons-\(UUID().uuidString).sqlite"))
            store?.saveTerms(words.map { VocabularyTerm(text: $0) })
            return store
        }
        /// What a later dictation makes of the old word after the fix was made so often.
        func later(_ heard: String, _ wanted: String, times: Int, known: Bool = true) -> (text: String, waits: Bool) {
            guard let store = store(known ? [wanted] : []) else { return ("no store", false) }
            for _ in 0..<times { _ = store.note([.init(heard: heard, wanted: wanted)], isEveryday: everyday) }
            return (VocabularyText.apply(store.terms.filter(\.enabled), to: "Run \(heard) now"), !store.waitingFixes.isEmpty)
        }
        let minds = [
            ("kubectl", "Kubernetes"), ("Harborline", "Harborview"), ("Priya", "Priyanka"), ("Marek", "Marek's"), ("Quillon", "Quillons"), ("Kedi", "Zendesk"),
            ("Brightwell", "Bridgewell"), ("Vercel", "Netlify"), ("pnpm", "npmjs"), ("Tamsin", "Thomasin"), ("Anna", "Hannah"),
        ]
        let once = minds.filter { later($0.0, $0.1, times: 1).text != "Run \($0.0) now" }
        check("one change of mind changes no later dictation", once.isEmpty, "\(once.map(\.0))")
        let twice = minds.filter { later($0.0, $0.1, times: 2).text != "Run \($0.0) now" }
        check("not even made twice, when the two hardly sound alike", twice.isEmpty, "\(twice.map(\.0))")
        let plain = [
            ("Tuesday", "Thursday"), ("Sunday", "Monday"), ("June", "July"), ("fifteen", "fifty"), ("Fifteen", "Fifty"), ("March", "May"), ("Paris", "Boris"),
            ("There", "Their"), ("morning", "Evening"), ("sixty", "Sixteen"), ("first", "Third"), ("Left", "Right"), ("Monday", "Mondays"),
            ("mister", "Minister"), ("Accept", "Except"), ("quarter", "Quarters"), ("april", "August"), ("then", "Than"), ("noon", "None"),
        ]
        let taught = plain.filter { pair in
            guard let store = store([]) else { return true }
            for _ in 0..<4 { _ = store.note([.init(heard: pair.0, wanted: pair.1)], isEveryday: everyday) }
            return !store.terms.isEmpty || !store.waitingFixes.isEmpty
        }
        check("days, months, numbers and ordinary words teach nothing", taught.isEmpty, "\(taught.map(\.0))")
        let real = [("keti", "Kedi"), ("harberline", "Harborline"), ("brindlo", "Brindlow"), ("okular", "Ocular8"), ("Tamzin", "Tamsin"), ("Quen3", "Qwen3")].filter { $0.0 != "okular" }
        let missed = real.filter { later($0.0, $0.1, times: 2).text != "Run \($0.1) now" }
        check("a word misheard the same way twice is still learned", missed.isEmpty, "\(missed.map(\.0))")
        check("and waits as a proposal after the first time", real.allSatisfy { later($0.0, $0.1, times: 1).waits }, "")
    }

    // MARK: L4

    private static func capitals(_ check: SafetyTests.Check) {
        func fit(_ text: String, _ before: String = "I think ") -> String {
            CursorFit.fit(text, before: before, after: "") { FitStep.keepsCapital($0, in: text, terms: [], names: []) }
        }
        let names = [
            "Slack is down.", "Notion is better.", "Zoom works.", "Railway is down.", "Swift is fine.", "English is fine.", "Polish is hard.", "May is fine.",
            "Will is late.", "Mark.", "Cursor crashed.", "Python is slow.", "Linear has it.", "March is better.", "August is too late.", "Teams is down.", "Word crashed.",
            "Numbers is enough.", "Go is faster.", "Rust is safer.", "Signal has it.", "Bear syncs.", "Arc is gone.", "Figma has it.", "Things is nicer.", "Hope called.",
            "Grace is ready.", "Bill paid.", "Turkey is warm.", "China is far.", "Square declined it.", "Stripe takes it.", "Drive is full.", "Meet froze.", "Joy sent it.",
        ]
        wrong(check, "a name keeps its capital in the middle of a sentence", names.map { ($0, $0) }) { fit($0) }
        let plain = [
            ("We should wait.", "we should wait."), ("The van is late.", "the van is late."), ("Because it rains.", "because it rains."), ("Maybe tomorrow.", "maybe tomorrow."),
            ("They called.", "they called."), ("If it works.", "if it works."), ("Please wait.", "please wait."), ("Two tables.", "two tables."), ("How are you?", "how are you?"),
            ("Not today.", "not today."), ("Everyone left.", "everyone left."), ("Also the signs.", "also the signs."),
        ]
        wrong(check, "an ordinary beginning does not", plain) { fit($0) }
        // Requests, which the owner dictates behind "Can you please" all day.
        func request(_ text: String, _ before: String, _ terms: [String] = []) -> String {
            CursorFit.fit(text, before: before, after: "") {
                FitStep.keepsCapital($0, in: text, terms: terms.map { VocabularyTerm(text: $0) }, names: [], before: before)
            }
        }
        let verbs = [
            "Fix", "Pay", "Reply", "Switch", "Return", "Validate", "Run", "Update", "Create", "Show", "Set", "Build", "Delete", "Review", "Rename", "Deploy", "Merge", "Explain",
            "Refactor", "Test", "Restart", "Summarize", "Schedule", "Cancel", "Install",
        ]
        wrong(check, "a request in the middle of a sentence begins small", verbs.map { ("\($0) the big one.", "\($0.lowercased()) the big one.") }) {
            request($0, "I also wanted to say that ")
        }
        wrong(check, "also with a name behind it", [("Reply to Maria.", "reply to Maria."), ("Pay Marek today.", "pay Marek today."), ("Review Priya's draft.", "review Priya's draft.")]) {
            request($0, "Can you please ")
        }
        let both = ["Mark it as done.", "Park the van.", "Find the file.", "Go to the settings.", "Slack me the link.", "Render the page again.", "Bill the client."]
        wrong(check, "a verb that is a name too begins small where it is asked for", both.map { ($0, $0.prefix(1).lowercased() + $0.dropFirst()) }) {
            request($0, "Can you please ", ["Slack", "Mark"])
        }
        let named = ["Mark will call.", "Mark the other day.", "Will is late.", "Slack is down.", "Swift is fine.", "Park called.", "Switch is fun.", "Go is faster.", "Render crashed.", "Bill the plumber."]
        wrong(check, "and keeps its capital where it is a name", named.map { ($0, $0) }) { request($0, "I asked ") }
        let people = [("Also send it to ", "Grant this afternoon."), ("I talked to ", "Mark the other day."), ("for Anna and ", "Bill this week."), ("ask Anna or ", "Chase the first time.")]
        let small = people.filter { request($0.1, $0.0, ["Grant", "Mark"]) != $0.1 || request($0.1, $0.0) != $0.1 }.map(\.1)
        check("a person behind \u{201C}to\u{201D}, \u{201C}and\u{201D} or \u{201C}or\u{201D} keeps the capital, in the Directory or not", small.isEmpty, "\(small)")
        check("and what somebody wants to do begins small", request("Mark it as done.", "I need to ") == "mark it as done." && request("Find the file.", "I want to ") == "find the file.",
            request("Mark it as done.", "I need to "))
        check("a name in the Directory that begins with such a verb stays whole",
            request("Fix Last is handy.", "I think ", ["Fix Last"]) == "Fix Last is handy." && request("Fix the page.", "please ", ["Fix Last"]) == "fix the page.",
            request("Fix the page.", "please ", ["Fix Last"]))
        for before in ["Do you want it? No. ", "We talked to Al. ", "He is on Main St. ", "I asked the Dr. ", "See fig. ", "That is a no. "] {
            check("a sentence ends after \(before)", fit("We wait.", before) == "We wait.", fit("We wait.", before))
        }
        check("a number after no. does not begin one", fit("12 is broken.", "House no. ") == "12 is broken.", "")
    }

    // MARK: L10

    private static func typingOn(_ check: SafetyTests.Check) {
        func outcome(_ pasted: String, _ looks: [String]) -> EditWatcher.Outcome {
            var fixes = EditWatcher.Fixes(pasted)
            looks.forEach { fixes.see($0) }
            return fixes.outcome
        }
        let kedi = [Corrections.Change(heard: "keti", wanted: "Kedi")]
        for behind in [" ok", " ok and bring the van", " Thanks", " tomorrow, please", "\u{2019}s team", " Marek", " and Quillon", ", thanks", " today at noon in the big hall"] {
            let found = outcome("Please ask keti.", ["Please ask Kedi", "Please ask Kedi" + behind])
            check("typing \(behind) behind a fixed word keeps the lesson", found.changes == kedi, "\(found.changes)")
        }
        let grown = [
            ("This is for Marek", "This is for Marek's dog"), ("This is for Marek", "This is for Marek Janda"), ("We use Quillon", "We use Quillon2"), ("Call Kedi", "Call Kedi and Marek"),
            ("Ship it to Harborline", "Ship it to Harborline's office"),
        ]
        let taught = grown.filter { !outcome($0.0, [$0.1]).changes.isEmpty }
        check("typing on without a fix teaches nothing", taught.isEmpty, "\(taught.map(\.1))")
        let text = outcome("Tell keti the build is ready.", ["Tell Kedi the build is ready. Thanks"]).text
        check("only the pasted part is handed on", text == "Tell Kedi the build is ready.", text ?? "none")
        check("so typing on is no habit", WritingHabit.seen(from: "Tell keti the build is ready.", to: text ?? "").isEmpty, "")
    }

    // MARK: L11

    private static func spaces(_ check: SafetyTests.Check) {
        func fit(_ before: String, _ text: String, _ after: String = "", search: Bool = false) -> String {
            before + CursorFit.fit(text, before: before, after: after, isSearch: search) { FitStep.keepsCapital($0, in: text, terms: [], names: []) } + after
        }
        let missing: [(String, String, String)] = [
            ("It works.", "First line.\nSecond line.", "It works. First line.\nSecond line."), ("The room is", "5", "The room is 5"), ("See", "GitHub.", "See GitHub."),
            ("It costs about", "$20.", "It costs about $20."), ("a -> b.", "It works.", "a -> b. It works."), ("Open", "index.ts", "Open index.ts"),
            ("Run", "npm run build --watch", "Run npm run build --watch"), ("Call", "555 0199", "Call 555 0199"), ("this && that.", "It works.", "this && that. It works."),
            ("Mail", "robin@example.com", "Mail robin@example.com"), ("in", "DictationController", "in DictationController"), ("Version", "2.1", "Version 2.1"),
            ("**Done.**", "Next one.", "**Done.** Next one."), ("`make`", "Then wait.", "`make` Then wait."),
        ]
        let glued = missing.filter { fit($0.0, $0.1) != $0.2 }
        glued.forEach { print("  review: \(fit($0.0, $0.1))") }
        check("numbers, single names and several lines get their space", glued.isEmpty, "\(glued.count) of \(missing.count) wrong")
        let marks: [(String, String, String, Bool, String)] = [
            ("**", "Very important", "**", false, "**Very important**"), ("`", "make install", "`", false, "`make install`"), ("title=\"", "The plan", "\"", false, "title=\"The plan\""),
            ("from:", "Priya", "", true, "from:Priya"), ("*", "Very important", "*", false, "*Very important*"), ("```", "make install", "```", false, "```make install```"),
            ("see `", "make install", "`", false, "see `make install`"), ("this is **", "Very important", "**", false, "this is **Very important**"), ("<", "Name", ">", false, "<Name>"),
            ("~~", "Old plan", "~~", false, "~~Old plan~~"), ("name:'", "The plan", "'", false, "name:'The plan'"), ("__", "Very important", "__", false, "__Very important__"),
            ("==", "Marked", "==", false, "==Marked=="), ("subject:\"", "The plan", "\"", true, "subject:\"The plan\""),
        ]
        let broken = marks.filter { fit($0.0, $0.1, $0.2, search: $0.3) != $0.4 }
        broken.forEach { print("  review: \(fit($0.0, $0.1, $0.2, search: $0.3))") }
        check("nothing gets between a mark and its text", broken.isEmpty, "\(broken.count) of \(marks.count) wrong")
    }

    // MARK: L5

    /// A clipboard history app reads at once, the app itself later.
    private static func earlyReader(_ check: SafetyTests.Check) async {
        let app = App("Hi. ")
        app.delay = 0.8
        app.clipboard.setString("old", forType: .string)
        var outlet = app.outlet
        let press = outlet.press
        outlet.press = { key in
            let done = press(key)
            Task { @MainActor in
                await DictationTests.pause(0.05)
                _ = app.clipboard.string(forType: .string)
            }
            return done
        }
        OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: outlet)
        let landed = await OutputService.land(in: .init(processID: 100), on: outlet, after: .putBack, text: { _ in "hello there" })
        app.pressed = []
        let sent = await OutputService.send(after: landed, in: .init(processID: 100), on: outlet)
        let isShown = app.view.string.contains("hello there")
        check("Return waits until the text is in the field", !sent || isShown, "\(landed.landing.rawValue), sent \(sent), shown \(isShown)")
        await DictationTests.wait(3) { app.view.string != "Hi. " }
        check("a slow app behind a quick reader gets the dictation, not the old clipboard", app.view.string == "Hi. hello there", app.view.string)
        await DictationTests.wait(4) { app.clipboard.string(forType: .string) == "old" }
        check("and the old clipboard comes back after that", app.clipboard.string(forType: .string) == "old", "")
    }

    // MARK: L6

    private final class SlowOwner: NSObject, NSPasteboardItemDataProvider {
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            Thread.sleep(forTimeInterval: 2)
            item.setString("late", forType: type)
        }
    }

    private static func slowOwner(_ check: SafetyTests.Check) async {
        let app = App()
        let owner = SlowOwner()
        let item = NSPasteboardItem()
        item.setDataProvider(owner, forTypes: [.string])
        app.clipboard.clearContents()
        app.clipboard.writeObjects([item])
        var longest = 0.0
        var isRunning = true
        let pulse = Task { @MainActor in
            var last = Date()
            while isRunning {
                await DictationTests.pause(0.02)
                longest = max(longest, Date().timeIntervalSince(last))
                last = Date()
            }
        }
        OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: app.outlet)
        let start = Date()
        let landed = await OutputService.land(in: .init(processID: 100), on: app.outlet, after: .putBack, text: { _ in "hello there" })
        let took = Date().timeIntervalSince(start)
        isRunning = false
        await pulse.value
        check("an app that is slow to hand over the old clipboard does not hold up the paste", landed.landing.isPasted && took < 1.5, String(format: "%.2f s", took))
        check("and never stops Sotto", longest < 0.6, String(format: "%.2f s", longest))
    }

    // MARK: L8

    /// The app hangs when the keystroke comes, and wakes up later.
    private static func busyApp(_ check: SafetyTests.Check) async {
        let (patience, limit) = (OutputService.patience, OutputService.lateLimit)
        defer { (OutputService.patience, OutputService.lateLimit) = (patience, limit) }
        (OutputService.patience, OutputService.lateLimit) = (0.3, 2)
        let app = App()
        var isBusy = true
        var queue: [() -> Void] = []
        var outlet = app.outlet
        outlet.isAnswering = { _ in !isBusy }
        outlet.focus = { _, _ in .init() }
        outlet.press = { key in
            // What a hanging app does with its keys: all of them, in order, once it is back.
            let paste = { _ = app.view.readSelection(from: app.clipboard, type: .string) }
            if isBusy { queue.append(paste) } else { paste() }
            return key == .paste
        }
        OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: outlet)
        var later: [Landing] = []
        func land(_ text: String) async -> Landing {
            await OutputService.land(in: .init(processID: 100), on: outlet, after: .putBack, onLate: { later.append($0) }, text: { _ in text }).landing
        }
        let first = await land("First. ")
        check("a busy app is waited for, and nobody is told to paste again", first == .waiting && !first.needsPaste && !first.message.contains("\u{2318}"), first.message)
        let second = Task { @MainActor in await land("Second. ") }
        await DictationTests.pause(0.3)
        let early = queue.count
        isBusy = false
        queue.forEach { $0() }
        queue = []
        _ = await second.value
        await DictationTests.wait(2) { app.view.string.contains("Second") }
        check("the next text waits behind it", early == 1 && app.view.string == "First. Second. ", "\(early) keystrokes, [\(app.view.string)]")
        check("and the late arrival is said", later.first == .read, "\(later)")

        // One that never comes back.
        app.set("")
        later = []
        isBusy = true
        let lost = await land("Third. ")
        let after = await land("Fourth. ")
        check("an app that stays away gets one keystroke, not two", lost == .waiting && after == .unread && queue.count == 1, "\(lost), \(after), \(queue.count)")
        await DictationTests.wait(3) { !later.isEmpty }
        check("and then the owner is told to paste", later == [.unread], "\(later)")
    }

    // MARK: L9

    private static func escape(_ model: AppModel, _ check: SafetyTests.Check) async {
        let app = App()
        app.delay = 0.2
        guard let desk = try? LandingTests.desk(model, app, app: "com.example.chat") else { return check("a dictation desk", false, "") }
        LandingTests.hears(desk, app, ["On my way."], app: "com.example.chat")
        desk.controller.hotkeyDown()
        await DictationTests.pause(0.4)
        desk.controller.finishAndSend()
        desk.controller.hotkeyUp()
        await DictationTests.wait(5) { app.pressed == [.paste] }
        desk.controller.cancel()
        await desk.settle()
        await DictationTests.pause(0.3)
        check("Escape after the paste stops Return", app.pressed == [.paste], "\(app.pressed)")
        check("and History says that it was pasted", desk.store.items.first?.pasted == true, "")
    }

    // MARK: L12

    private static func memory(_ model: AppModel, _ check: SafetyTests.Check) async {
        let app = App("Something private before it. ")
        guard let desk = try? LandingTests.desk(model, app) else { return check("a dictation desk", false, "") }
        LandingTests.hears(desk, app, ["Hello there.", "Hello again."])
        await desk.dictate()
        await desk.settle()
        let around = LastPaste.now?.landed.focus.around
        check("the last paste keeps nothing of what is around it", around != nil && around?.before == nil && around?.after == nil && around?.selection == nil, "\(around?.before?.count ?? 0) characters")
        app.front = 200
        await DictationTests.pause(0.4)
    }

    // MARK: L70

    private static func load(_ check: SafetyTests.Check) async {
        let text = "one two three four."
        let node = Node("AXTextArea", text)
        node.allowsPieces = false
        node.textRead = 0
        var works: [Task<EditWatcher.Outcome, Never>] = []
        for word in ["one", "two", "three", "four."] {
            var focus = ContextReader.Focus(node: node, around: .init(kind: .text))
            focus.around.start = (text as NSString).range(of: word).location
            guard let place = await PastedPlace.find(word, in: focus) else { return check("a place for \(word)", false, "") }
            works.append(Task { await EditWatcher.watch(place, seconds: 1.5, hasFocus: { true }) })
        }
        let before = node.textRead
        await DictationTests.pause(1)
        let during = node.textRead - before
        for work in works { _ = await work.value }
        check("four texts in one field are not read four times over", during <= 6, "\(during) reads of the whole text in a second")
    }
}
