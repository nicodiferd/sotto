import AppKit
import SwiftUI

enum DashboardTab: String, CaseIterable, Identifiable {
    case home, search, meetings, history, dictionary, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .search: return "Search"
        case .meetings: return "Meetings"
        case .history: return "History"
        case .dictionary: return "Directory"
        case .settings: return "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .meetings: return "person.2.wave.2"
        case .history: return "clock.arrow.circlepath"
        case .dictionary: return "person.text.rectangle"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
final class DashboardNavigation: ObservableObject {
    @Published var tab: DashboardTab = .home { didSet { if tab != oldValue { pages = [] } } }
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
}

/// The one regular window. Sotto shows a Dock icon only while it is open.
@MainActor
final class DashboardWindow: NSObject, NSWindowDelegate {
    static let shared = DashboardWindow()

    private var window: NSWindow?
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
            .environmentObject(model.controller)
            .environmentObject(model.asker)
            .environmentObject(model.meetings)
            .environmentObject(model.settings)
            .environmentObject(model.models)
            .environmentObject(model.permissions)
            .environmentObject(model.backups)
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
        if behind {
            window?.orderBack(nil)
            return
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

struct DashboardView: View {
    @EnvironmentObject private var navigation: DashboardNavigation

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
        NavigationSplitView {
            List(DashboardTab.allCases, selection: Binding(get: { navigation.tab }, set: { choose($0 ?? .home) })) {
                tab in
                Label(tab.title, systemImage: tab.symbol).tag(tab)
                    // The whole row, not only the words.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    // The tab that is already chosen: back to it from a page.
                    .simultaneousGesture(TapGesture().onEnded { if navigation.tab == tab { navigation.pages = [] } })
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 220)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 6) {
                    Image(systemName: Practice.isOn ? "theatermasks.fill" : "lock.fill").accessibilityHidden(true)
                    // The copy looks like the real one and may be open next to it.
                    Text(Practice.isOn ? "Practice copy, made-up data" : "Everything stays on this Mac")
                }
                .font(.caption)
                .foregroundStyle(Practice.isOn ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(.secondary))
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            // Pages go on top, so the tab below is as it was on the way back.
            NavigationStack(path: $navigation.pages) {
                Group {
                    switch navigation.tab {
                    case .home: HomeView()
                    case .search: SearchView()
                    case .meetings: MeetingsView()
                    case .history: HistoryView()
                    case .dictionary: DictionaryView()
                    case .settings: SettingsView()
                    }
                }
                .navigationDestination(for: PersonRef.self) { PersonView(person: $0) }
            }
        }
        .tint(Theme.accent)
        .background {
            Button("Search Everything") { navigation.openSearch() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}
