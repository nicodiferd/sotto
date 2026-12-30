import AppKit
import SwiftUI

/// Lets a script reach what cannot be clicked from behind other windows:
/// menus (open ones take over the screen), the window size and the look, and
/// what VoiceOver would read. Only in the practice copy: it takes one command
/// at a time from the file `do.txt` in the folder of the run and answers in
/// `done.txt`. No menu is ever opened.
///
///     menus                     every menu button in the window, with its items
///     choose 3 > Same Person As > Priya
///     tab dictionary            a tab, or a row of Settings: settings:keep
///     person dana lopez         the "Said by" filter; nothing for anyone
///     when Last 7 days          the date filter
///     press Delete All Data…   a button by its name, also one that opens a sheet
///     size 780x520, dark, light
///     voiceover                 role, label and value of everything in the window
@MainActor
enum PracticeDriver {
    private static var timer: Timer?

    static func start() {
        guard Practice.isOn else { return }
        let ask = Paths.root.appendingPathComponent("do.txt"), answer = Paths.root.appendingPathComponent("done.txt")
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            Task { @MainActor in
                guard let text = try? String(contentsOf: ask, encoding: .utf8) else { return }
                try? FileManager.default.removeItem(at: ask)
                try? run(text.trimmingCharacters(in: .whitespacesAndNewlines)).write(to: answer, atomically: true, encoding: .utf8)
            }
        }
    }

    private static var windows: [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) || $0.isSheet } }

    private static func run(_ command: String) -> String {
        let word = command.prefix { $0 != " " }
        // Screens describe themselves only once somebody has asked the app the way VoiceOver does.
        var asked: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier), kAXWindowsAttribute as CFString, &asked)
        let rest = command.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
        switch word {
        case "menus":
            return menuButtons().enumerated().map { "\($0 + 1) \(name($1))\n" + items(menu(of: $1), "  ") }.joined(separator: "\n")
        case "choose":
            let path = rest.components(separatedBy: " > ")
            let buttons = menuButtons()
            guard let number = Int(path[0]), buttons.indices.contains(number - 1) else { return "no such menu" }
            return choose(menu(of: buttons[number - 1]), Array(path.dropFirst()))
        case "tab":
            DashboardWindow.shared.navigation.open(rest)
            return rest
        case "person":
            // Its menu is not a button of its own, so only what it sets can be tried.
            DashboardWindow.shared.navigation.searchPerson = rest.isEmpty ? nil : rest
            return "\(DashboardWindow.shared.navigation.searchPerson ?? "anyone")"
        case "when":
            guard let when = SearchDates.When.allCases.first(where: { $0.title == rest }) else { return SearchDates.When.allCases.map(\.title).joined(separator: ", ") }
            DashboardWindow.shared.navigation.searchDates.when = when
            return rest
        case "size":
            let parts = rest.split(separator: "x").compactMap { Double($0) }
            guard parts.count == 2, let window = windows.first(where: { !$0.isSheet }) else { return "no size" }
            window.setContentSize(NSSize(width: max(parts[0], window.contentMinSize.width), height: max(parts[1], window.contentMinSize.height)))
            return "\(window.frame.size)"
        case "dark", "light":
            NSApp.appearance = NSAppearance(named: word == "dark" ? .darkAqua : .aqua)
            return "\(word)"
        case "press":
            // Buttons that open a sheet. Those that open a file dialog would come to the front.
            guard !["Markdown", "JSON"].contains(where: rest.contains) else { return "opens a file dialog" }
            guard let button = windows.reversed().lazy.compactMap({ find(rest, in: $0) }).first else { return "no such button" }
            button.perform(NSSelectorFromString("accessibilityPerformPress"))
            return "pressed \(rest)"
        case "voiceover":
            return windows.map { read($0, "") }.joined(separator: "\n")
        default:
            return "unknown command"
        }
    }

    // MARK: Menus

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func menuButtons() -> [NSPopUpButton] {
        windows.compactMap(\.contentView).flatMap(views).compactMap { $0 as? NSPopUpButton }.filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    private static func name(_ button: NSPopUpButton) -> String {
        "[\(button.accessibilityLabel() ?? "")] title [\(button.accessibilityTitle() ?? "")] value [\(button.accessibilityValue() ?? "")]"
    }

    /// The items as they would be when opened: SwiftUI fills a menu when its button is about to show it.
    private static func menu(of button: NSPopUpButton) -> NSMenu? {
        guard let menu = button.menu, let owner = menu.delegate as? NSObject else { return button.menu }
        let willShow = NSSelectorFromString("popUpButtonCell:willShowMenu:")
        if menu.items.count < 2, owner.responds(to: willShow) { owner.perform(willShow, with: button.cell, with: menu) }
        return fresh(menu)
    }

    private static func fresh(_ menu: NSMenu?) -> NSMenu? {
        guard let menu else { return nil }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        if menu.items.isEmpty { menu.delegate?.menuWillOpen?(menu) }
        return menu
    }

    private static func items(_ menu: NSMenu?, _ indent: String) -> String {
        (menu?.items ?? []).filter { !$0.isHidden }.map { item in
            if item.isSeparatorItem { return indent + "---\n" }
            return indent + item.title + (item.isEnabled ? "" : " (off)") + "\n" + (item.hasSubmenu ? items(fresh(item.submenu), indent + "  ") : "")
        }.joined()
    }

    private static func choose(_ menu: NSMenu?, _ path: [String]) -> String {
        guard let menu, let title = path.first, let index = menu.items.firstIndex(where: { $0.title == title && $0.isEnabled }) else {
            return "not there: \(path.first ?? "")\n" + items(menu, "  ")
        }
        if path.count > 1 { return choose(fresh(menu.items[index].submenu), Array(path.dropFirst())) }
        menu.performActionForItem(at: index)
        return "chose \(title)"
    }

    /// Not everything on the screen says that it is an accessibility element, so it is asked one question at a time.
    private static func ask(_ element: NSObject, _ question: String) -> Any? {
        let selector = NSSelectorFromString(question)
        return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
    }

    private static func children(_ element: NSObject) -> [NSObject] { (ask(element, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject } }

    private static func find(_ name: String, in element: NSObject) -> NSObject? {
        if ask(element, "accessibilityRole") as? String == "AXButton",
            [ask(element, "accessibilityLabel") as? String, ask(element, "accessibilityTitle") as? String].contains(name)
        {
            return element
        }
        for child in children(element) {
            if let found = find(name, in: child) { return found }
        }
        return nil
    }

    // MARK: VoiceOver

    /// Everything VoiceOver would read in a window, for the self test.
    static func spoken(in window: NSWindow) -> String { read(window, "") }

    private static func read(_ element: NSObject, _ indent: String) -> String {
        guard indent.count < 60 else { return "" }
        let below = children(element).map { read($0, indent + " ") }.joined()
        let parts = [
            ask(element, "accessibilityLabel") as? String, ask(element, "accessibilityTitle") as? String,
            ask(element, "accessibilityValue").map { "= \($0)" }, (ask(element, "accessibilityHelp") as? String).map { "help \($0)" },
        ].compactMap { $0 }.filter { !$0.isEmpty && $0 != "= " }
        let role = (ask(element, "accessibilityRole") as? String ?? "?").replacingOccurrences(of: "AX", with: "")
        if parts.isEmpty, !["Button", "MenuButton", "PopUpButton", "Image", "TextField", "CheckBox"].contains(role) { return below }
        return indent + role + ": " + parts.joined(separator: " | ") + "\n" + below
    }
}
