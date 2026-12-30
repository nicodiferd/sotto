import AppKit
import SwiftUI

enum DashboardTab: String, CaseIterable, Identifiable {
    case home, search, meetings, history, dictionary, settings
    /// New in 4.0, below the others in the sidebar.
    case review, trials, quality
    var id: String { rawValue }

    /// Command-1 to 6, in this order.
    static let main: [DashboardTab] = [.home, .search, .meetings, .history, .dictionary, .settings]
    static let four: [DashboardTab] = [.review, .trials, .quality]

    var title: String {
        switch self {
        case .home: return "Home"
        case .search: return "Search"
        case .meetings: return "Meetings"
        case .history: return "History"
        case .dictionary: return "Directory"
        case .settings: return "Settings"
        case .review: return "What\u{2019}s new"
        case .trials: return "Tests"
        case .quality: return "Quality"
        }
    }

    /// As a command in a menu, where macOS writes every word with a capital.
    var command: String { self == .review ? "What\u{2019}s New" : title }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .meetings: return "person.2.wave.2"
        case .history: return "clock.arrow.circlepath"
        case .dictionary: return "person.text.rectangle"
        case .settings: return "gearshape"
        case .review: return "sparkles"
        case .trials: return "arrow.left.arrow.right"
        case .quality: return "chart.bar"
        }
    }
}

/// What is folded on the owner's To do.
enum PersonFold { case maybe, older }

@MainActor
final class DashboardNavigation: ObservableObject {
    @Published var tab: DashboardTab = .home {
        didSet {
            guard tab != oldValue else { return }
            pages = []
            meeting = nil
            // A hint belongs to the page it was shown on. `open(_:hint:)` sets
            // its hint after the tab, so a new one survives.
            hint = nil
        }
    }
    /// A meeting opened on top of a page, at one of its lines. Back leads to the page.
    @Published var meeting: MeetingPlace?
    /// The fold of the owner's To do that a link on Home asked for, read once by that page.
    @Published var personFold: PersonFold?
    /// The calendar meeting New Meeting should be filled in with, read once by its sheet.
    var plannedMeeting: CalendarMeeting?
    /// The tab a person's page should open on, read once by that page.
    @Published var personPart: PersonView.Part?
    /// Kept here so a search is still there after a look at another tab. In
    /// memory only: what was searched for is never written down.
    @Published var searchText = ""
    @Published var searchKind: SearchFilter.Kind?
    @Published var searchPerson: String?
    @Published var searchDates = SearchDates()
    /// Goes up each time the search field is asked for.
    @Published var searchRequests = 0
    var searchRequestsSeen = 0
    /// The result that is open.
    @Published var searchChoice = SearchChoice()

    var searchFilter: SearchFilter {
        let dates = searchDates.range()
        return SearchFilter(kind: searchKind, person: searchPerson, from: dates.from, to: dates.to)
    }

    /// The pages opened on top of a tab: people, one from another.
    @Published var pages: [PersonRef] = []

    /// Opens the page of whoever has this name. Does nothing for "Speaker 2".
    func openPerson(named name: String) {
        let model = AppModel.shared
        let book = PeopleBook(terms: model.store.terms, ownName: model.settings.meetingName)
        if let person = book.person(named: name) { open(person) }
    }

    func open(_ person: PersonRef) {
        if pages.last?.id != person.id { pages.append(person) }
    }

    func openSearch() {
        pages = []
        tab = .search
        searchRequests += 1
    }

    /// One line shown above a screen for a moment: how to try what was just opened.
    @Published var hint: String?
    /// The row of Settings to show, by its name in `SettingsView`.
    @Published var settingsTarget: String?
    /// Goes up each time Correct is asked for from a menu or a key.
    @Published var correctRequests = 0
    var correctSeen = 0
    /// The dictation History should open on. History takes it and clears it.
    @Published var historyChoice: String?
    /// Goes up each time the window closes: what a page only showed for a moment goes then.
    @Published var closed = 0
    /// New Meeting and "Which is better?" are sheets over whatever tab is open.
    @Published var planningMeeting = false
    @Published var choosing = false

    /// Settings, About: where What's new, Tests and Quality are opened from.
    static let about = "settings:about"

    /// Opens a place by name: a tab ("history"), a row of Settings
    /// ("settings:keep"), or "choices".
    func open(_ place: String, hint: String? = nil) {
        let parts = place.split(separator: ":", maxSplits: 1).map(String.init)
        pages = []
        if parts.first == "choices" {
            tab = .trials
            choosing = true
        } else if let tab = parts.first.flatMap(DashboardTab.init(rawValue:)) {
            if tab == .search { openSearch() } else { self.tab = tab }
            if tab == .settings { settingsTarget = parts.count > 1 ? parts[1] : nil }
        }
        self.hint = hint
    }

    /// Command-E: the dictation that is selected in History, or the last one.
    func correct(_ id: String? = nil) {
        pages = []
        if let id { historyChoice = id }
        tab = .history
        correctRequests += 1
    }
}

/// The one regular window. Sotto shows a Dock icon only while it is open.
@MainActor
final class DashboardWindow: NSObject, NSWindowDelegate {
    static let shared = DashboardWindow()

    private var window: NSWindow?
    var isShown: Bool { window?.isVisible == true }
    let navigation = DashboardNavigation()

    /// The dashboard with every object it observes. Also used by the self
    /// test to render screenshots without showing the window.
    func makeRootView(tab: DashboardTab? = nil) -> some View {
        if let tab { navigation.tab = tab }
        return environment(DashboardView())
    }

    /// Gives a screen every object the dashboard's screens observe.
    func environment(_ view: some View) -> some View {
        let model = AppModel.shared
        return view
            .environmentObject(model)
            .environmentObject(model.store)
            .environmentObject(model.store.index)
            .environmentObject(model.store.personal)
            .environmentObject(model.controller)
            .environmentObject(model.asker)
            .environmentObject(model.meetings)
            .environmentObject(model.captions)
            .environmentObject(model.settings)
            .environmentObject(model.models)
            .environmentObject(model.permissions)
            .environmentObject(model.backups)
            .environmentObject(model.trials)
            .environmentObject(model.choices)
            .environmentObject(model.todos)
            .environmentObject(navigation)
    }

    /// `behind` opens it under the other windows and leaves the keyboard alone.
    func show(_ tab: DashboardTab? = nil, behind: Bool = false) {
        if tab != nil { navigation.pages = [] }
        if tab == .search { navigation.openSearch() } else if let tab { navigation.tab = tab }
        if window == nil {
            let root = makeRootView()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 940, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.title = Practice.isOn ? "Sotto Practice" : "Sotto"
            window.contentViewController = NSHostingController(rootView: root)
            window.setContentSize(NSSize(width: 940, height: 640))
            window.contentMinSize = NSSize(width: 780, height: 520)
            window.isReleasedWhenClosed = false
            // macOS keeps no copy of the window's contents, search text included.
            window.isRestorable = false
            window.delegate = self
            window.setFrameAutosaveName("SottoDashboard")
            window.center()
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        DashboardMenus.shared.install()
        if behind {
            window?.orderBack(nil)
            return
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        navigation.closed += 1
        NSApp.setActivationPolicy(.accessory)
    }

    var hasSheet: Bool { window?.attachedSheet != nil }

    /// SwiftUI builds its menus again now and then, without ours.
    func windowDidBecomeKey(_ notification: Notification) { DashboardMenus.shared.install() }

    /// Command-F: the search field of the tab in front, or Search when it has none.
    func find() {
        if let field = window?.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first, navigation.pages.isEmpty {
            field.beginSearchInteraction()
        } else {
            navigation.openSearch()
        }
    }
}

/// The keys of the window, in menus where they can be found: Command-1 to 6
/// for the tabs, Command-comma, Command-N, Command-E and Command-F. A screen
/// that has its own use for one of them (a person's page has Command-1 to 4
/// and Command-F) gets the key first, because buttons come before menus.
@MainActor
final class DashboardMenus: NSObject, NSMenuItemValidation {
    /// Grey while a sheet is open, so that the keys do nothing then.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { !isSheetOpen() }

    static let shared = DashboardMenus()
    private static let mark = "sotto."

    private func item(_ title: String, _ key: String, _ name: String, shift: Bool = false, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = shift ? [.command, .shift] : [.command]
        item.target = self
        item.identifier = NSUserInterfaceItemIdentifier(Self.mark + name)
        return item
    }

    private func separator(_ name: String) -> NSMenuItem {
        let item = NSMenuItem.separator()
        item.identifier = NSUserInterfaceItemIdentifier(Self.mark + name)
        return item
    }

    private func strip(_ menu: NSMenu) {
        for item in menu.items.reversed() {
            if item.identifier?.rawValue.hasPrefix(Self.mark) == true { menu.removeItem(item) } else if let sub = item.submenu { strip(sub) }
        }
    }

    /// Puts our items into the menu bar, once. With the switch off they are taken out.
    func install() {
        let main = NSApp.mainMenu ?? NSMenu()
        if NSApp.mainMenu == nil { NSApp.mainMenu = main }
        strip(main)
        guard AppSettings.shared.isOn(.menus) else { return }

        func menu(_ title: String, at index: Int) -> NSMenu {
            if let found = main.items.first(where: { $0.submenu?.title == title })?.submenu { return found }
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.identifier = NSUserInterfaceItemIdentifier(Self.mark + "menu." + title)
            top.submenu = NSMenu(title: title)
            main.insertItem(top, at: min(index, main.items.count))
            return top.submenu!
        }

        // An app that only lives in the menu bar may have no menus of its own yet.
        if main.items.isEmpty {
            let top = NSMenuItem(title: "Sotto", action: nil, keyEquivalent: "")
            top.identifier = NSUserInterfaceItemIdentifier(Self.mark + "menu.app")
            top.submenu = NSMenu(title: "Sotto")
            top.submenu?.addItem(NSMenuItem(title: "Quit Sotto", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
            main.addItem(top)
        }
        if let app = main.items.first?.submenu {
            let at = min(1, app.items.count)
            app.insertItem(separator("app.line"), at: at)
            app.insertItem(item("Settings\u{2026}", ",", "settings", #selector(openSettings)), at: at + 1)
            app.insertItem(item("What\u{2019}s New in \(Review.version)", "", "review", #selector(openReview)), at: at + 2)
        }
        let file = menu("File", at: 1)
        file.insertItem(item("New Meeting", "n", "meeting", #selector(newMeeting)), at: 0)
        file.insertItem(separator("file.line"), at: 1)
        let edit = menu("Edit", at: 2)
        edit.addItem(separator("edit.line"))
        edit.addItem(item("Find\u{2026}", "f", "find", #selector(find)))
        edit.addItem(item("Search Everything", "f", "search", shift: true, #selector(searchAll)))
        edit.addItem(item("Fix Dictation\u{2026}", "e", "correct", #selector(correct)))

        let before = main.items.firstIndex { $0.submenu?.title == "Window" } ?? main.items.count
        let go = menu("Go", at: before)
        for (index, tab) in DashboardTab.main.enumerated() {
            let entry = item(tab.title, "\(index + 1)", "go." + tab.rawValue, #selector(openTab(_:)))
            entry.representedObject = tab.rawValue
            go.addItem(entry)
        }
        go.addItem(separator("go.line"))
        for tab in DashboardTab.four {
            let entry = item(tab.command, "", "go." + tab.rawValue, #selector(openTab(_:)))
            entry.representedObject = tab.rawValue
            go.addItem(entry)
        }
    }

    /// Every item of ours, for the self test.
    var items: [NSMenuItem] {
        func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
        return (NSApp.mainMenu.map(all) ?? []).filter { $0.identifier?.rawValue.hasPrefix(Self.mark) == true && !$0.isSeparatorItem }
    }

    private var navigation: DashboardNavigation { DashboardWindow.shared.navigation }

    /// A sheet is open on the window: something is being typed or decided in
    /// it. Going elsewhere would take the screen under it away, and the text with it.
    var isSheetOpen: () -> Bool = { DashboardWindow.shared.hasSheet }

    @objc func openTab(_ sender: NSMenuItem) {
        guard !isSheetOpen() else { return }
        guard let tab = (sender.representedObject as? String).flatMap(DashboardTab.init(rawValue:)) else { return }
        navigation.pages = []
        if tab == .search { navigation.openSearch() } else { navigation.tab = tab }
    }

    @objc func openSettings() { if !isSheetOpen() { navigation.open("settings") } }
    @objc func openReview() { if !isSheetOpen() { navigation.open("review") } }
    @objc func find() { if !isSheetOpen() { DashboardWindow.shared.find() } }
    @objc func searchAll() { if !isSheetOpen() { navigation.openSearch() } }
    @objc func correct() { if !isSheetOpen() { navigation.correct() } }

    @objc func newMeeting() {
        guard !isSheetOpen() else { return }
        navigation.pages = []
        navigation.tab = .meetings
        if !AppModel.shared.meetings.isRecording { navigation.planningMeeting = true }
    }
}

/// The six pages, and below them the promise the app keeps. With the switch
/// off, the pages of 4.0 have a section of their own as they had.
struct DashboardSidebar: View {
    @EnvironmentObject private var navigation: DashboardNavigation
    @EnvironmentObject private var settings: AppSettings

    /// What is new in 4.0 and switched on has a place below the tabs.
    private var four: [DashboardTab] {
        DashboardTab.four.filter { $0 == .review || ($0 == .trials && settings.isOn(.trials)) || ($0 == .quality && settings.isOn(.quality)) }
    }

    private func row(_ tab: DashboardTab) -> some View {
        Label(tab.title, systemImage: tab.symbol).tag(tab)
            // The whole row, not only the words.
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                // The tab that is already chosen: back to it from a page.
                if navigation.tab == tab {
                    navigation.pages = []
                } else if tab == .settings, navigation.isUnderSettings(settings) {
                    // The row is already marked, so the list does not tell us.
                    navigation.open(DashboardNavigation.about)
                }
            })
    }

    /// A click on Search is ready for typing. Arrowing past it in the sidebar
    /// must not pull the keyboard out of the sidebar.
    private func choose(_ tab: DashboardTab) {
        let type = NSApp.currentEvent?.type
        if tab == .search, type == .leftMouseDown || type == .leftMouseUp {
            navigation.openSearch()
        } else {
            navigation.tab = tab
        }
    }

    var body: some View {
        List(selection: Binding(get: { navigation.marked(settings) }, set: { choose($0 ?? .home) })) {
            ForEach(DashboardTab.main) { row($0) }
            if !settings.isOn(.shortSidebar) {
                Section("Sotto \(Review.version)") {
                    ForEach(four) { row($0) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: Theme.Space.s4) {
                Image(systemName: Practice.isOn ? "theatermasks.fill" : "lock.fill").accessibilityHidden(true)
                // The copy looks like the real one and may be open next to it.
                Text(Practice.isOn ? "Practice copy, made-up data" : "Everything stays on this Mac")
            }
            .font(.caption)
            .foregroundStyle(Practice.isOn ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(.secondary))
            .padding(Theme.Space.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension DashboardNavigation {
    /// What's new, Tests or Quality is open, as a page of Settings, About.
    func isUnderSettings(_ settings: AppSettings) -> Bool { settings.isOn(.shortSidebar) && DashboardTab.four.contains(tab) }
    /// The row of the sidebar that is marked.
    func marked(_ settings: AppSettings) -> DashboardTab { isUnderSettings(settings) ? .settings : tab }
}

struct DashboardView: View {
    @EnvironmentObject private var navigation: DashboardNavigation
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        NavigationSplitView {
            DashboardSidebar().navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 220)
        } detail: {
            // Pages go on top, so the tab below is as it was on the way back.
            NavigationStack(path: $navigation.pages) {
                Group {
                    switch navigation.tab {
                    case .home: HomeView()
                    case .search: SearchView()
                    case .meetings: MeetingsView()
                    case .history: HistoryView()
                    case .dictionary: if AppSettings.shared.isOn(.newDirectory) { DirectoryView() } else { DictionaryView() }
                    case .settings: SettingsView()
                    case .review: ReviewView()
                    case .trials: TrialsView()
                    case .quality: QualityView()
                    }
                }
                .toolbar {
                    if navigation.isUnderSettings(settings) {
                        ToolbarItem(placement: .navigation) {
                            Button { navigation.open(DashboardNavigation.about) } label: {
                                Label("Settings", systemImage: "chevron.left").labelStyle(.titleAndIcon)
                            }
                            .help("Back to Settings")
                        }
                    }
                }
                .navigationDestination(for: PersonRef.self) { PersonView(person: $0) }
                .navigationDestination(item: $navigation.meeting) { place in
                    FoundDetail(source: .meeting, itemID: place.id, hit: place.hit, cited: place.hit.map { [$0.line] } ?? []) { navigation.meeting = nil }
                        .navigationTitle(AppModel.shared.store.meeting(place.id)?.title ?? "Meeting")
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let hint = navigation.hint { HintBar(text: hint) { navigation.hint = nil } }
            }
        }
        .tint(Theme.accent)
        .background {
            Button("Search Everything") { navigation.openSearch() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .opacity(0)
                .accessibilityHidden(true)
        }
        .sheet(isPresented: $navigation.planningMeeting) { NewMeetingSheet() }
        .onChange(of: settings.isOn(.menus)) { _, _ in DashboardMenus.shared.install() }
        .onChange(of: settings.isOn(.strongColors)) { _, strong in Theme.isStrong = strong }
        // The colours are worked out when something is drawn: draw it all again.
        .id(settings.isOn(.strongColors))
    }
}

/// How to try what was just opened. It stays until it is closed or another
/// page is opened: a page does not move without a click.
private struct HintBar: View {
    let text: String
    let close: () -> Void

    var body: some View {
        PaneBar {
            Image(systemName: "lightbulb").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.Space.s12)
            Button("Close", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Close this hint")
        }
        .font(.callout)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Try it: \(text)")
    }
}
