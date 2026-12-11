import AppKit
import SwiftUI

enum DashboardTab: String, CaseIterable, Identifiable {
    case home, meetings, history, dictionary, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .meetings: return "Meetings"
        case .history: return "History"
        case .dictionary: return "Dictionary"
        case .settings: return "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .meetings: return "person.2.wave.2"
        case .history: return "clock.arrow.circlepath"
        case .dictionary: return "character.book.closed"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
final class DashboardNavigation: ObservableObject {
    @Published var tab: DashboardTab = .home
}

/// The one regular window. Sotto shows a Dock icon only while it is open.
@MainActor
final class DashboardWindow: NSObject, NSWindowDelegate {
    static let shared = DashboardWindow()

    private var window: NSWindow?
    private let navigation = DashboardNavigation()

    /// The dashboard with every object it observes. Also used by the self
    /// test to render screenshots without showing the window.
    func makeRootView(tab: DashboardTab? = nil) -> some View {
        if let tab { navigation.tab = tab }
        let model = AppModel.shared
        return DashboardView()
            .environmentObject(model)
            .environmentObject(model.store)
            .environmentObject(model.controller)
            .environmentObject(model.meetings)
            .environmentObject(model.settings)
            .environmentObject(model.models)
            .environmentObject(model.permissions)
            .environmentObject(model.backups)
            .environmentObject(navigation)
    }

    func show(_ tab: DashboardTab? = nil) {
        if let tab { navigation.tab = tab }
        if window == nil {
            let root = makeRootView()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 940, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.title = "Sotto"
            window.contentViewController = NSHostingController(rootView: root)
            window.setContentSize(NSSize(width: 940, height: 640))
            window.contentMinSize = NSSize(width: 780, height: 520)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setFrameAutosaveName("SottoDashboard")
            window.center()
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

struct DashboardView: View {
    @EnvironmentObject private var navigation: DashboardNavigation

    var body: some View {
        NavigationSplitView {
            List(DashboardTab.allCases, selection: Binding(get: { navigation.tab }, set: { navigation.tab = $0 ?? .home })) {
                tab in
                Label(tab.title, systemImage: tab.symbol).tag(tab)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 220)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                    Text("Everything stays on this Mac")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            switch navigation.tab {
            case .home: HomeView()
            case .meetings: MeetingsView()
            case .history: HistoryView()
            case .dictionary: DictionaryView()
            case .settings: SettingsView()
            }
        }
        .tint(Theme.accent)
    }
}
