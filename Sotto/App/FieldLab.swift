import AppKit
import ApplicationServices
import WebKit

/// `Sotto --selftest --field-lab`: reads real fields through Accessibility, in
/// a second process of Sotto's own (`--field-host`). Its window sits outside
/// the screen, is never in front and never has the keyboard, so somebody can
/// go on working. No key is pressed and no other app is looked at.
///
/// It needs Accessibility access, which a command started from a terminal does
/// not have, and an unlocked screen: while it is locked, macOS answers every
/// question about a window as if it were asked about the app. Started as an app it uses Sotto's own:
///
///     open -g -n -W --stdout /tmp/lab.txt build/Build/Products/Debug/Sotto.app --args --selftest --field-lab
@MainActor
enum FieldLab {
    // MARK: The window

    private static var host: Host?

    /// Shows the fields and does what it is told, one line at a time:
    /// `paste <field> <clipboard name>` puts the clipboard into a field.
    static func beHost() async {
        let host = Host()
        self.host = host
        await DictationTests.wait(8) { host.isLoaded }
        print("READY \(host.isLoaded)")
        fflush(stdout)
        // Until the other side goes away.
        while let line = await ContextReader.offMain({ readLine() }) {
            let parts = line.split(separator: " ").map(String.init)
            if parts.count == 3, parts[0] == "paste" { await host.paste(NSPasteboard(name: .init(parts[2])), into: parts[1]) }
            print("DONE")
            fflush(stdout)
        }
    }

    @MainActor
    private final class Host: NSObject, WKNavigationDelegate {
        let window = NSWindow(contentRect: NSRect(x: -9_000, y: -9_000, width: 600, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        let text = NSTextView(frame: NSRect(x: 0, y: 600, width: 500, height: 80))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        var isLoaded = false

        override init() {
            super.init()
            window.title = "Field lab"
            window.isReleasedWhenClosed = false
            let line = NSTextField(frame: NSRect(x: 0, y: 560, width: 300, height: 24))
            line.stringValue = "One line"
            let empty = NSTextField(frame: NSRect(x: 0, y: 530, width: 300, height: 24))
            empty.placeholderString = "Write here"
            let search = NSSearchField(frame: NSRect(x: 0, y: 500, width: 300, height: 24))
            let secret = NSSecureTextField(frame: NSRect(x: 0, y: 470, width: 300, height: 24))
            secret.stringValue = "hunter2"
            let label = NSTextField(labelWithString: "Ask Oleksandr about Quillon")
            label.frame = NSRect(x: 0, y: 440, width: 300, height: 24)
            text.string = "We met Kedi at the harbor."
            text.setSelectedRange(NSRange(location: 7, length: 4))
            [text, line, empty, search, secret, label, web].forEach { window.contentView?.addSubview($0) }
            web.navigationDelegate = self
            web.loadHTMLString("""
                <p>Thandiwe moved the Harborline release</p>
                <textarea id=area placeholder="Write a note">I think we wait</textarea>
                <textarea id=blank placeholder="Write a note"></textarea>
                <div id=edit contenteditable role=textbox aria-multiline=true>Bring the tables</div>
                <input id=secret type=password value=hunter2>
                <input id=fake type=text aria-label="Your password" value=hunter2>
                """, baseURL: nil)
            window.orderBack(nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { isLoaded = true }

        func paste(_ board: NSPasteboard, into field: String) async {
            if field == "text" {
                text.readSelection(from: board, type: .string)
                return
            }
            let value = board.string(forType: .string) ?? ""
            _ = try? await web.callAsyncJavaScript(
                "const e = document.getElementById(id); e.focus(); return document.execCommand('insertText', false, value)",
                arguments: ["id": field, "value": value], contentWorld: .page)
        }
    }

    // MARK: The reader

    static func run(check: @escaping SafetyTests.Check) async {
        guard AXIsProcessTrusted() else { return check("Accessibility access for the field lab", false, "start it with open, see FieldLab.swift") }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        guard session?["CGSSessionScreenIsLocked"] == nil else { return check("an unlocked screen for the field lab", false, "nothing was tried: macOS shows no window to Accessibility while the screen is locked") }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--selftest", "--field-host"]
        (process.standardInput, process.standardOutput) = (input, output)
        guard (try? process.run()) != nil else { return check("the lab window opens", false, "") }
        defer { process.terminate() }
        let lines = Lines(output.fileHandleForReading)
        guard await lines.next(from: "READY") else { return check("the lab window opens", false, "") }
        let pid = process.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        check("the lab window is not in front", front != pid && front != getpid(), "")

        let app = AXNode.app(pid)
        // Web contents are only built once somebody asks for them.
        var nodes: [AXNode] = []
        for _ in 0..<30 {
            nodes = await ContextReader.offMain { all(app) }
            if nodes.contains(where: { $0.string("AXDOMIdentifier") == "edit" }) { break }
            await DictationTests.pause(0.1)
        }
        // Codes only, to tell a closed door from an empty room.
        let answers = await ContextReader.offMain { () -> String in
            [kAXRoleAttribute, kAXChildrenAttribute, kAXWindowsAttribute, kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute].map { name in
                var value: CFTypeRef?
                let code = AXUIElementCopyAttributeValue(app.element, name as CFString, &value).rawValue
                return "\(name) \(code)" + ((value as? [AnyObject]).map { " (\($0.count))" } ?? "")
            }.joined(separator: ", ")
        }
        check("the lab window can be asked", nodes.count > 5, "\(nodes.count) elements, \(answers)")
        func web(_ id: String) -> AXNode? { nodes.first { $0.string("AXDOMIdentifier") == id } }
        func native(_ role: String, _ value: String?) -> AXNode? {
            nodes.first { $0.string("AXDOMIdentifier") == nil && $0.string("AXRole") == role && (value == nil || $0.string("AXValue") == value) }
        }
        func around(_ node: AXNode?) -> FieldReader.Around? { node.map { FieldReader.around($0) } }
        let text = native("AXTextArea", nil)
        check("a text view is read around its selection", around(text)?.before == "We met " && around(text)?.selection == "Kedi" && around(text)?.after == " at the harbor.", "\(String(describing: around(text)))")
        check("a text field is a field", around(native("AXTextField", "One line"))?.kind == .text, "\(String(describing: around(native("AXTextField", "One line"))))")
        let empty = nodes.first { $0.string("AXPlaceholderValue") == "Write here" }
        check("a placeholder of a text field is not text", around(empty)?.kind == .text && (around(empty)?.before ?? "").isEmpty, "\(String(describing: around(empty)))")
        let search = nodes.first { $0.string("AXSubrole") == "AXSearchField" }
        check("a search field is one", around(search)?.kind == .search, "\(String(describing: around(search)))")
        let secrets = nodes.filter { $0.string("AXSubrole") == "AXSecureTextField" } + [web("fake")].compactMap { $0 }
        check("password fields are not read", secrets.count == 3 && secrets.allSatisfy { FieldReader.around($0) == .init(kind: .secure) }, "\(secrets.count) found")
        for (id, wanted) in [("area", "I think we wait"), ("edit", "Bring the tables")] {
            let found = around(web(id))
            check("the web \(id == "area" ? "textarea" : "editor") is a field with text", found?.kind == .text && ((found?.before ?? "") + (found?.after ?? "")).contains(wanted), "\(String(describing: found))")
        }
        check("an empty web field is empty", around(web("blank"))?.before.map { $0.isEmpty } ?? false, "\(String(describing: around(web("blank"))))")

        // The context, with names from the window.
        let reading = ContextReading(DictationContext())
        let began = Date()
        await ContextReader.offMain { ContextReader.look(app, field: text, bundleID: nil, names: true, until: Date().addingTimeInterval(ContextReader.limit), reading) }
        let took = Int(Date().timeIntervalSince(began) * 1_000)
        let names = reading.current.names ?? []
        check("names are read from labels and the web page", ["Oleksandr", "Quillon", "Harborline"].allSatisfy { one in names.contains { $0.contains(one) } }, "\(names), \(took) ms")
        check("and nothing from the password", !names.contains { $0.contains("hunter") }, "")
        check("within the budget", took < 400, "\(took) ms")

        // Paste, receipt, and the text again in the field. The clipboard is the lab's own.
        let board = NSPasteboard(name: .init("app.sotto.lab.\(getpid())"))
        defer { board.releaseGlobally() }
        for (id, node) in [("text", text), ("area", web("area")), ("edit", web("edit"))] {
            guard let node else { continue }
            board.clearContents()
            board.setString("old", forType: .string)
            if id == "text" { _ = node.select(NSRange(location: 7, length: 4)) }
            var focus = ContextReader.Focus(node: node, around: FieldReader.around(node))
            let outlet = OutputService.LandingOutlet(
                clipboard: board, front: { pid }, focus: { _, _ in focus },
                press: { key in
                    guard key == .paste else { return false }
                    input.fileHandleForWriting.write(Data("paste \(id) \(board.name.rawValue)\n".utf8))
                    return true
                })
            OutputService.outlet = .init(canPaste: { true }, copy: { _ in }, paste: { false }, landing: outlet)
            let start = Date()
            let landed = await OutputService.land(in: .init(processID: pid), on: outlet, after: .putBack, text: { _ in "Thandiwe" })
            check("another process that reads the text is noticed (\(id))", landed.landing == .read, "\(landed.landing.rawValue), \(Int(Date().timeIntervalSince(start) * 1_000)) ms")
            _ = await lines.next(from: "DONE")
            await DictationTests.wait(3) { board.string(forType: .string) == "old" }
            check("and the clipboard is given back (\(id))", board.string(forType: .string) == "old", "")
            // A page that never had the keyboard may have put it at another place than it said.
            if id != "text" { focus.around.start = FieldReader.around(node).start.map { $0 - 8 } }
            let place = await PastedPlace.find("Thandiwe", in: focus, within: 1)
            check("the pasted text is found again (\(id))", place != nil, "start \(String(describing: focus.around.start)), now \(String(describing: FieldReader.around(node).start))")
            if let place {
                let isSelected = node.select(NSRange(location: place.start, length: 8))
                await DictationTests.pause(0.1)
                check("and can be selected, for the swap (\(id))", isSelected && node.range("AXSelectedTextRange") == NSRange(location: place.start, length: 8), "\(isSelected), \(String(describing: node.range("AXSelectedTextRange")))")
            }
        }
        // Several lines, of which a web editor makes paragraphs.
        if let node = web("edit") {
            let text = "Three things:\nthe tables\nthe signs"
            let focus = ContextReader.Focus(node: node, around: FieldReader.around(node))
            board.clearContents()
            board.setString(text, forType: .string)
            input.fileHandleForWriting.write(Data("paste edit \(board.name.rawValue)\n".utf8))
            _ = await lines.next(from: "DONE")
            var near = focus
            near.around.start = focus.around.start ?? 0
            let place = await PastedPlace.find(text, in: near, within: 1)
            check("a text of several lines is found in a web editor", place != nil, String(describing: node.string("AXValue")))
        }
        // The same field asked for a second time, and two others in the same window.
        let again = await ContextReader.offMain { all(app) }
        func place(_ node: AXNode?) -> FieldPlace { FieldPlace(node: node, label: around(node)?.label) }
        func second(_ id: String) -> AXNode? { again.first { $0.string("AXDOMIdentifier") == id } }
        check("a field is known again, and two in one window are told apart",
            ["area", "blank", "edit"].allSatisfy { place(web($0)).match(place(second($0))) == .same } && place(web("area")).match(place(second("blank"))) == .other
                && place(text).match(place(second("edit"))) == .other && place(nil).match(place(text)) == .unknown, "")
        OutputService.outlet = OutputService.system
        let after = NSWorkspace.shared.frontmostApplication?.processIdentifier
        check("and it never came to the front", after != pid && after != getpid(), "")
    }

    private nonisolated static func all(_ app: AXNode) -> [AXNode] {
        var found: [AXNode] = []
        func walk(_ node: AXNode, _ depth: Int) {
            guard found.count < 400, depth < 30 else { return }
            found.append(node)
            node.children.forEach { walk($0 as! AXNode, depth + 1) }
        }
        // A window that nobody can see is still in the list of windows.
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(app.element, kAXWindowsAttribute as CFString, &value)
        ((value as? [AXUIElement]) ?? []).forEach { walk(AXNode($0), 0) }
        return found
    }

    /// What the window says, line by line.
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""

        init(_ handle: FileHandle) {
            handle.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard let self, !data.isEmpty else { return }
                self.lock.withLock { self.text += String(decoding: data, as: UTF8.self) }
            }
        }

        /// Waits for a line that begins like this, and takes it.
        @MainActor
        func next(from start: String) async -> Bool {
            // The condition may be asked again after it was true, so looking and taking are apart.
            guard await DictationTests.wait(12, { self.lock.withLock { self.text.contains(start) } }) else { return false }
            lock.withLock { if let range = text.range(of: start) { text.removeSubrange(..<range.upperBound) } }
            return true
        }
    }
}
