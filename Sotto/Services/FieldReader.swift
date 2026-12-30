import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Something on screen that can be asked about itself: an element of another
/// app through Accessibility, or a view of the self test. Every call may take
/// a moment, so none of this runs on the main thread.
protocol FieldNode {
    /// The process it belongs to, when that is known.
    var processID: pid_t? { get }
    func string(_ attribute: String) -> String?
    func int(_ attribute: String) -> Int?
    /// In UTF-16 units, like everything about text here.
    func range(_ attribute: String) -> NSRange?
    func text(in range: NSRange) -> String?
    func isSettable(_ attribute: String) -> Bool
    func select(_ range: NSRange) -> Bool
    func node(_ attribute: String) -> FieldNode?
    var children: [FieldNode] { get }
    func isSame(as other: FieldNode) -> Bool
}

/// An element of another app. A call that takes longer than the timeout
/// fails, so an app that hangs costs a moment and nothing more.
struct AXNode: FieldNode, @unchecked Sendable {
    let element: AXUIElement

    /// For one question.
    static let timeout: Float = 0.12

    init(_ element: AXUIElement) {
        self.element = element
        AXUIElementSetMessagingTimeout(element, Self.timeout)
    }

    var processID: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    /// Whatever has the keyboard on this Mac. A panel such as Spotlight has it
    /// without its app being the one in front.
    static var focusedAnywhere: AXNode? { AXNode(AXUIElementCreateSystemWide()).node(kAXFocusedUIElementAttribute) as? AXNode }

    static func app(_ pid: pid_t) -> AXNode { AXNode(AXUIElementCreateApplication(pid)) }

    private func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    func string(_ attribute: String) -> String? {
        let value = value(attribute)
        if let url = value as? URL { return url.absoluteString }
        // The classes of an element on a web page.
        if let list = value as? [String] { return list.joined(separator: " ") }
        return (value as? String) ?? (value as? NSAttributedString)?.string
    }

    func int(_ attribute: String) -> Int? { value(attribute) as? Int }

    func range(_ attribute: String) -> NSRange? {
        guard let value = value(attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func text(in range: NSRange) -> String? {
        var wanted = CFRange(location: range.location, length: range.length)
        var text: CFTypeRef?
        guard let value = AXValueCreate(.cfRange, &wanted),
            AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, value, &text) == .success
        else { return nil }
        return text as? String
    }

    func isSettable(_ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    func select(_ range: NSRange) -> Bool {
        var wanted = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &wanted) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    func node(_ attribute: String) -> FieldNode? {
        guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXNode(value as! AXUIElement)
    }

    var children: [FieldNode] {
        // A long list only shows a part of itself.
        let visible = value(kAXVisibleChildrenAttribute) as? [AXUIElement] ?? []
        let all = visible.isEmpty ? value(kAXChildrenAttribute) as? [AXUIElement] ?? [] : visible
        return all.map(AXNode.init)
    }

    func isSame(as other: FieldNode) -> Bool { (other as? AXNode).map { CFEqual($0.element, element) } ?? false }
}

extension FieldNode {
    var processID: pid_t? { nil }
}

/// Questions about a text field.
enum FieldReader {
    /// The text around the cursor.
    struct Around: Equatable, Sendable {
        var kind = FieldKind.unknown
        /// Nil when the field does not tell.
        var before: String?
        /// The whole selection, never a part of it: nil when it is longer than `selectionLimit`.
        var selection: String?
        var after: String?
        /// How long the selection is, also when it is too long to be read.
        var selected: Int?
        /// Where the selection starts, and how long the whole text is.
        var start: Int?
        var length: Int?
        /// The hidden field of a terminal, in which a text never shows.
        var isTerminal = false
        /// What the field is called.
        var label: String?
    }

    /// How much is read on each side of the cursor.
    static let window = 1_000
    static let selectionLimit = 6_000
    /// A field with more than this is only read in pieces.
    static let wholeLimit = 200_000

    /// Some app has asked macOS to keep what is typed to itself.
    static var isSecureInputOn: Bool { IsSecureEventInputEnabled() }

    // MARK: What it is

    private static let fields = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
    /// Takes no text in any app. Lists, tables and cells are not here: a spreadsheet does take it.
    private static let controls: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXSliderRole,
        kAXImageRole, "AXLink", kAXMenuBarItemRole, kAXMenuItemRole, kAXIncrementorRole, kAXDisclosureTriangleRole,
        kAXColorWellRole,
    ]
    /// In the Finder, pasting without a field leaves a text clipping behind.
    private static let lists: Set<String> = [kAXOutlineRole, kAXListRole, kAXTableRole, kAXBrowserRole, kAXGridRole, kAXScrollAreaRole, kAXGroupRole]

    /// Words that name a field nobody should read, also when a web page
    /// forgot to mark it as one for passwords.
    private static let secretWords = [
        "password", "passwort", "passcode", "passphrase", "passkey", "secret key", "recovery key", "recovery phrase", "one-time code",
        "verification code", "security code", "cvv", "cvc", "card number", "social security",
    ]

    static func kind(of node: FieldNode, bundleID: String? = nil) -> FieldKind { named(node, bundleID: bundleID).kind }

    private static func named(_ node: FieldNode, bundleID: String?) -> (kind: FieldKind, label: String?) {
        let role = node.string(kAXRoleAttribute) ?? ""
        let subrole = node.string(kAXSubroleAttribute) ?? ""
        if subrole == kAXSecureTextFieldSubrole || role == kAXSecureTextFieldSubrole { return (.secure, nil) }
        let takesText = fields.contains(role) ? node.isSettable(kAXValueAttribute) || node.isSettable(kAXSelectedTextAttribute)
            : node.isSettable(kAXSelectedTextAttribute)
        guard takesText else {
            if controls.contains(role) { return (.notText, nil) }
            return bundleID == "com.apple.finder" && lists.contains(role) ? (.notText, nil) : (.unknown, nil)
        }
        let label = [kAXPlaceholderValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXDOMIdentifier"]
            .compactMap { node.string($0)?.prefix(200).lowercased() }.joined(separator: "\n")
        // Address bars and find fields that are not marked as such.
        let isLine = role == kAXTextFieldRole || role == kAXComboBoxRole
        let words = Set(label.split { !$0.isLetter }.map(String.init))
        let isSearch = subrole == kAXSearchFieldSubrole || isLine && !words.isDisjoint(with: ["search", "find", "filter", "address", "url"])
        if secretWords.contains(where: label.contains) {
            // One line labelled "Password" asks for one. A large field, or a search, only
            // talks about it: nothing there is read, and pasting goes on as in 3.0.
            return (isLine && !isSearch ? .secure : .unknown, nil)
        }
        return (isSearch ? .search : .text, label.isEmpty ? nil : label)
    }

    /// Whether this is a real password field. Asks for nothing else about it.
    static func isPasswordField(_ node: FieldNode) -> Bool {
        node.string(kAXSubroleAttribute) == kAXSecureTextFieldSubrole || node.string(kAXRoleAttribute) == kAXSecureTextFieldSubrole
    }

    /// The hidden field behind a terminal that is drawn on a web page, as in
    /// Orca, VS Code and other apps built on xterm.js. What stands in it is not
    /// the line being typed.
    static func isTerminal(_ node: FieldNode) -> Bool {
        if node.string("AXDOMClassList")?.split(separator: " ").contains("xterm-helper-textarea") == true { return true }
        return node.string(kAXRoleAttribute) == kAXTextAreaRole && node.string(kAXDescriptionAttribute)?.lowercased() == "terminal input"
    }

    /// What has the keyboard in this app.
    static func focused(in app: FieldNode) -> FieldNode? { app.node(kAXFocusedUIElementAttribute) }

    // MARK: Its text

    static func around(_ node: FieldNode, bundleID: String? = nil, window: Int = window) -> Around {
        let named = named(node, bundleID: bundleID)
        var found = Around(kind: named.kind)
        found.label = named.label
        guard found.kind.takesText else { return found }
        found.isTerminal = isTerminal(node)
        guard !found.isTerminal, let selected = node.range(kAXSelectedTextRangeAttribute) else { return found }
        guard let text = FieldText(node, near: selected, window: window) else { return found }
        found.length = text.length
        found.start = selected.location
        found.selected = selected.length
        // A placeholder is not text, and some web editors leave an invisible mark in an empty field.
        if text.isOnlyPlaceholder {
            (found.before, found.selection, found.after, found.start, found.length, found.selected) = ("", "", "", 0, 0, 0)
            return found
        }
        guard selected.location + selected.length <= text.length else { return found }
        let end = selected.location + selected.length
        guard let before = text.slice(max(0, selected.location - window), selected.location),
            let after = text.slice(end, min(text.length, end + window))
        else { return found }
        (found.before, found.after) = (clean(before), clean(after))
        if selected.length <= selectionLimit { found.selection = text.slice(selected.location, end).map(clean) }
        return found
    }

    /// Web pages use hard spaces and marks without a width.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
    }

    // MARK: The window

    /// Visible text of the window, nearest to the reader's eyes last. Stops at
    /// the node limit or the deadline, whichever comes first.
    static func windowText(of window: FieldNode, except field: FieldNode?, nodes limit: Int = 800, until deadline: Date) -> [String] {
        var texts: [String] = []
        var visited = 0
        func walk(_ node: FieldNode, _ depth: Int) {
            guard visited < limit, depth < 40, Date() < deadline else { return }
            visited += 1
            if let field, node.isSame(as: field) { return }
            let role = node.string(kAXRoleAttribute) ?? ""
            if fields.contains(role) {
                // Something to read, such as the lines of a terminal. A field that can be
                // written in is somebody's half finished text, or a password.
                guard role == kAXTextAreaRole, !node.isSettable(kAXValueAttribute), node.string(kAXSubroleAttribute) != kAXSecureTextFieldSubrole
                else { return }
                if let shown = node.range(kAXVisibleCharacterRangeAttribute), shown.length > 0,
                    let text = node.text(in: NSRange(location: shown.location, length: min(shown.length, 8_000))) {
                    texts.append(clean(text))
                }
                return
            }
            if role == kAXStaticTextRole || role == "AXHeading" || role == "AXLink" {
                let text = node.string(kAXValueAttribute) ?? node.string(kAXTitleAttribute) ?? ""
                if !text.isEmpty { texts.append(clean(String(text.prefix(2_000)))) }
                if role == kAXStaticTextRole { return }
            }
            if role == kAXMenuBarRole || role == kAXMenuRole || role == kAXScrollBarRole { return }
            node.children.forEach { walk($0, depth + 1) }
        }
        walk(window, 0)
        return texts
    }
}

/// The text of a field, whole when it is short, in pieces when it is long.
struct FieldText {
    let length: Int
    private let node: FieldNode
    private let whole: [UInt16]?
    let isOnlyPlaceholder: Bool

    init?(_ node: FieldNode, near: NSRange? = nil, window: Int = FieldReader.window) {
        self.node = node
        let count = node.int(kAXNumberOfCharactersAttribute)
        let isLong = (count ?? 0) > FieldReader.wholeLimit
        // Pieces are only worth it for a long text: each is a question of its own.
        let value = isLong ? nil : node.string(kAXValueAttribute)
        whole = value.map { Array($0.utf16) }
        guard let length = whole?.count ?? count else { return nil }
        self.length = length
        guard let value, length <= 400 else {
            isOnlyPlaceholder = false
            return
        }
        let shown = FieldReader.clean(value).trimmingCharacters(in: .whitespacesAndNewlines)
        let placeholder = (node.string(kAXPlaceholderValueAttribute) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        isOnlyPlaceholder = (shown.isEmpty && !value.contains(" ") && !value.contains("\n"))
            || (!placeholder.isEmpty && shown == placeholder && (near.map { $0.location == 0 && $0.length == 0 } ?? true))
            || (count == 0 && length > 0)
    }

    /// Never cuts a character that takes two units in half.
    func slice(_ from: Int, _ to: Int) -> String? {
        guard from >= 0, to <= length, from <= to else { return nil }
        guard from < to else { return "" }
        guard let whole else { return node.text(in: NSRange(location: from, length: to - from)) }
        var (from, to) = (from, to)
        if from > 0, UTF16.isTrailSurrogate(whole[from]) { from += 1 }
        if to < whole.count, UTF16.isLeadSurrogate(whole[to - 1]) { to -= 1 }
        return from < to ? String(decoding: whole[from..<to], as: UTF16.self) : ""
    }

    /// Where this text is, nearest to `hint` when it is there more than once.
    /// Compared without the difference between kinds of spaces. When it has
    /// several lines, it is also found where an editor made paragraphs of them:
    /// those end in one line break, in two, or in none.
    func find(_ text: String, near hint: Int) -> NSRange? {
        func plain(_ units: [UInt16]) -> [UInt16] { units.map { $0 == 0xA0 || $0 == 0x2028 ? 0x20 : $0 == 0x0D ? 0x0A : $0 } }
        let wanted = plain(Array(text.utf16))
        guard !wanted.isEmpty else { return nil }
        // Around the hint first; the whole of it only when it is at hand.
        let from = whole == nil ? max(0, hint - wanted.count - 2_000) : 0
        let to = whole == nil ? min(length, hint + wanted.count + 2_000) : length
        let units: [UInt16]
        if let whole { units = plain(whole) } else {
            guard let piece = slice(from, to) else { return nil }
            units = plain(Array(piece.utf16))
        }
        var best: Int?
        // Without its line breaks the text is shorter in the field than it was pasted.
        for start in 0..<max(0, units.count - wanted.count + 1) where units[start] == wanted[0] {
            guard units[start..<start + wanted.count].elementsEqual(wanted) else { continue }
            if best.map({ abs($0 + from - hint) > abs(start + from - hint) }) ?? true { best = start }
        }
        if let best { return NSRange(location: best + from, length: wanted.count) }
        return Self.lines(of: wanted, in: units, near: hint - from).map { NSRange(location: $0.lowerBound + from, length: $0.count) }
    }

    /// The same lines one behind the other, whatever empty space is between them.
    private static func lines(of wanted: [UInt16], in units: [UInt16], near hint: Int) -> Range<Int>? {
        // Spaces, line breaks, and marks without a width.
        func isEmpty(_ unit: UInt16) -> Bool { [0x20, 0x0A, 0x09, 0x200B, 0xFEFF, 0x2029, 0xFFFC].contains(unit) }
        let lines = wanted.split(separator: 0x0A).map { line in
            Array(line.drop(while: isEmpty).reversed().drop(while: isEmpty).reversed())
        }.filter { !$0.isEmpty }
        guard lines.count > 1 else { return nil }
        var best: Range<Int>?
        for start in units.indices where units[start] == lines[0][0] {
            var at = start
            let isThere = lines.enumerated().allSatisfy { index, line in
                if index > 0 { while at < units.count, isEmpty(units[at]) { at += 1 } }
                guard at + line.count <= units.count, units[at..<at + line.count].elementsEqual(line) else { return false }
                at += line.count
                return true
            }
            if isThere, best.map({ abs($0.lowerBound - hint) > abs(start - hint) }) ?? true { best = start..<at }
        }
        return best
    }
}
