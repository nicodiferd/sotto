import AppKit
import SwiftUI

@main
struct SottoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// Before anything reads the history or the key.
    init() { Practice.refuseOutsideTheCopy() }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(
                controller: AppModel.shared.controller, meetings: AppModel.shared.meetings,
                store: AppModel.shared.store)
        } label: {
            MenuBarLabel(controller: AppModel.shared.controller, meetings: AppModel.shared.meetings)
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hud: HUDController?
    private var meetingPrompt: MeetingPromptController?

    func applicationWillTerminate(_ notification: Notification) { Practice.cleanUp() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        if AppModel.isSelfTest {
            Task {
                let code = await SelfTest.run(model: model)
                exit(code)
            }
            return
        }
        // Whatever else was asked for: the copy only ever runs on made-up data.
        if Practice.isOn { return model.boot() }
        if LearnCommand.isRequested {
            model.backups.keepOlderHistory()
            Task { exit(await LearnCommand.run(model: model)) }
            return
        }
        if MeetingCommand.isRequested {
            Task { exit(await MeetingCommand.run(model: model)) }
            return
        }
        hud = HUDController(controller: model.controller)
        meetingPrompt = MeetingPromptController(watcher: model.watcher)
        model.boot()

        // First launch, or anything still needing setup, opens the dashboard.
        let needsSetup = !model.settings.hasLaunchedBefore
            || model.permissions.microphone != .authorized
            || !Transcriber.isDownloaded
            || (model.settings.cleanupEnabled
                && !model.settings.isPolishModelDownloaded(model.settings.polishModelID))
        if needsSetup {
            model.settings.hasLaunchedBefore = true
            DashboardWindow.shared.show()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        DashboardWindow.shared.show()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

struct MenuBarLabel: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var meetings: MeetingController

    var body: some View {
        switch controller.phase {
        case .recording:
            Image(systemName: "record.circle.fill")
                .accessibilityLabel("Sotto, recording")
        case .transcribing, .polishing:
            Image(systemName: "ellipsis.circle")
                .accessibilityLabel("Sotto, working")
        default:
            // A meeting shows as recording the whole time it runs.
            if meetings.isRecording {
                Image(systemName: "record.circle.fill")
                    .accessibilityLabel("Sotto, recording a meeting")
            } else {
                Image(nsImage: MenuBarIcon.idle)
                    .accessibilityLabel("Sotto")
            }
        }
    }
}

struct MenuBarContent: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var meetings: MeetingController
    @ObservedObject var store: Store
    @ObservedObject var settings = AppSettings.shared

    private var recent: [Dictation] {
        Array(store.items.filter { $0.status == .done && !$0.deliveredText.isEmpty }.prefix(5))
    }

    var body: some View {
        Button(controller.isRecording ? "Stop Dictation" : "Start Dictation") {
            controller.toggle()
        }
        Text("Shortcut: \(Hotkeys.dictateDescription)")

        Divider()

        Button(meetings.isRecording ? "Stop Meeting" : "Start Meeting") {
            meetings.toggle()
            DashboardWindow.shared.show(.meetings)
        }

        Divider()

        if recent.isEmpty {
            Text("No dictations yet")
        } else {
            Section("Recent, click to copy") {
                ForEach(recent) { item in
                    Button(preview(item)) { controller.copy(item) }
                }
            }
            Button("Paste Last Dictation") { controller.pasteLast() }
        }

        Picker("Cleanup", selection: Binding(
            get: { settings.cleanupEnabled ? settings.cleanupStyle.rawValue : "off" },
            set: { value in
                if let style = AppSettings.CleanupStyle(rawValue: value) {
                    settings.cleanupStyle = style
                    settings.cleanupEnabled = true
                } else {
                    settings.cleanupEnabled = false
                }
            })
        ) {
            Text("Off").tag("off")
            ForEach(AppSettings.CleanupStyle.allCases) { Text($0.title).tag($0.rawValue) }
        }

        Divider()

        Button("Open Sotto") { DashboardWindow.shared.show() }
        Button("Search…") { DashboardWindow.shared.show(.search) }
        Button("Meetings") { DashboardWindow.shared.show(.meetings) }
        Button("History") { DashboardWindow.shared.show(.history) }
        Button("Settings…") { DashboardWindow.shared.show(.settings) }

        Divider()

        Button("Quit Sotto") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func preview(_ item: Dictation) -> String {
        let text = item.deliveredText.replacingOccurrences(of: "\n", with: " ")
        return text.count > 48 ? String(text.prefix(48)) + "…" : text
    }
}
