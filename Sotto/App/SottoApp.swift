import AppKit
import SwiftUI

/// The icon in the menu bar belongs to the app the owner uses, and to nothing
/// else: a landing runs dozens of self tests at once, each in a process of its
/// own, and each of them used to put an icon there.
@main
@MainActor
enum Main {
    static func main() {
        StartFlags.atStart()
        if showsInMenuBar { SottoApp.main() } else { QuietApp.main() }
    }

    /// The practice copy shows its menu when it is asked to: `--practice --menu-bar`.
    static var showsInMenuBar: Bool {
        if Practice.isOn { return CommandLine.arguments.contains("--menu-bar") }
        return !AppModel.isSelfTest && !LearnCommand.isRequested && !MeetingCommand.isRequested && !ScreensCommand.isRequested
    }
}

struct SottoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// Before anything reads the history or the key.
    init() { AppDelegate.beforeAnything() }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(
                controller: AppModel.shared.controller, meetings: AppModel.shared.meetings,
                captions: AppModel.shared.captions, store: AppModel.shared.store, places: AppModel.shared.personal.places, models: AppModel.shared.models)
        } label: {
            MenuBarLabel(controller: AppModel.shared.controller, meetings: AppModel.shared.meetings, captions: AppModel.shared.captions)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Self tests, commands and the practice copy: the same app without the icon.
/// The scene is never opened, SwiftUI only wants to have one.
struct QuietApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() { AppDelegate.beforeAnything() }

    var body: some Scene {
        Settings { EmptyView() }
            // Without its menu item: the window brings its own, with the same key.
            .commands { CommandGroup(replacing: .appSettings) {} }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hud: HUDController?
    private var meetingPrompt: MeetingPromptController?
    private var standAside: StandAside?

    static func beforeAnything() {
        Practice.refuseOutsideTheCopy()
        OnlyOne.atLaunch()
        ProbeCommand.runIfAsked()
    }

    /// Quit from Sotto's own menus asks about a meeting that is being recorded, and about
    /// captions that are nowhere else. Logging out and another Sotto come as an event from
    /// outside, and are not held up.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let (captions, meetings) = (AppModel.shared.captions, AppModel.shared.meetings)
        // First: a note that cannot take the last words makes them words to ask about.
        if !OnlyOne.isAside { captions.saveKept() }
        let isFree = Self.isDecided || Practice.isOn || OnlyOne.isAside || NSAppleEventManager.shared().currentAppleEvent != nil
        switch QuitQuestion.about(isRecording: meetings.isRecording, hasUnkept: captions.hasUnkept, isFree: isFree) {
        case nil: return .terminateNow
        case .captions: captions.closeAsked { NSApp.terminate(nil) }
        case .meeting: askAboutMeeting(meetings)
        }
        return .terminateCancel
    }

    /// Quitting was decided already, for example by deleting everything.
    static var isDecided = false
    private var isAsking = false

    private func askAboutMeeting(_ meetings: MeetingController) {
        guard !isAsking else { return }
        isAsking = true
        Task {
            let words = QuitQuestion.words
            let answer = await AsidePanel.show(words.title, words.text, words.buttons, while: { meetings.isRecording })
            isAsking = false
            guard answer == 1 else { return }
            meetings.stop()
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        OnlyOneTry.atQuit()
        AppModel.shared.store.finishRemoving()
        AppModel.shared.store.personal.flush()
        Practice.cleanUp()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        if AppModel.isSelfTest {
            Task {
                let code = await SelfTest.run(model: model)
                model.settings.removeSelfTestSuite()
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
        if ScreensCommand.isRequested {
            Task { exit(await ScreensCommand.run(model: model)) }
            return
        }
        let hud = HUDController(controller: model.controller, settings: model.settings)
        hud.model.onFix = { FixLast.shared.open(model) }
        self.hud = hud
        meetingPrompt = MeetingPromptController(watcher: model.watcher)
        model.boot()
        PillHotkeys.register(model)
        if let window = model.captionsWindow { CaptionHotkeys.register(model, window) }
        // From here on it has keys to let go of.
        let aside = StandAside(model)
        aside.start()
        standAside = aside

        // First launch, or anything still needing setup, opens the dashboard.
        let needsSetup = !model.settings.hasLaunchedBefore
            || model.permissions.microphone != .authorized
            || !Transcriber.isDownloaded
            || (model.settings.cleanupEnabled
                && !model.settings.isPolishModelDownloaded(model.settings.polishModelID))
        if needsSetup {
            model.settings.hasLaunchedBefore = true
            DashboardWindow.shared.show()
        } else if Review.opensItself(Review.version, seen: model.settings[.reviewsShown]) {
            // Once after the update. Setup comes first, so then it waits a launch.
            // 4.0 keeps its own note of this (`reviewShown`), which is left as it is.
            model.settings[.reviewsShown].append(Review.version)
            DashboardWindow.shared.show(.review)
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

/// What Quit asks about, apart from the app so that it can be checked.
enum QuitQuestion {
    case meeting, captions

    static func about(isRecording: Bool, hasUnkept: Bool, isFree: Bool) -> QuitQuestion? {
        isFree ? nil : isRecording ? .meeting : hasUnkept ? .captions : nil
    }

    /// Return goes on: it is the answer that loses nothing.
    static let words = (
        title: "A meeting is being recorded", text: "The rest of it would be missing. What was recorded so far is kept, and finished when Sotto opens again.",
        buttons: ["Go On", "End and Quit"])
}

struct MenuBarLabel: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var meetings: MeetingController
    @ObservedObject var captions: CaptionsController
    @ObservedObject var settings = AppSettings.shared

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
                // Two people, so that it cannot be taken for a dictation.
                Image(systemName: settings.isOn(.pillMenu) ? "person.2.wave.2.fill" : "record.circle.fill")
                    .accessibilityLabel("Sotto, recording a meeting")
            } else if captions.isListeningAlone {
                Image(systemName: "record.circle.fill")
                    .accessibilityLabel("Sotto, listening for captions")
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
    @ObservedObject var captions: CaptionsController
    @ObservedObject var store: Store
    @ObservedObject var places: AppPlaces
    @ObservedObject var models: ModelStatus
    @ObservedObject var settings = AppSettings.shared

    private var recent: [Dictation] {
        Array(store.items.filter { $0.status == .done && !$0.deliveredText.isEmpty }.prefix(5))
    }

    var body: some View {
        Button(controller.isRecording ? "Stop Dictation" : "Start Dictation") {
            controller.toggle()
        }
        Text(MenuWords.keys(Hotkeys.dictateDescription))
        if settings.isOn(.pillMenu) {
            ForEach(MenuWords.modelLines(models, cleanupWanted: settings.cleanupEnabled), id: \.self) { Text($0) }
            if settings.isOn(.pillCancelCare), controller.canUndoCancel {
                Button("Undo Cancel") { controller.undoCancel() }
            }
        }

        Divider()

        Button(meetings.isRecording ? "Stop Meeting" : "New Meeting") {
            MenuWords.meeting(meetings, AppModel.shared.watcher)
        }
        if let window = AppModel.shared.captionsWindow, let title = MenuWords.captions(captions, isShown: window.isShown, meetings: meetings.isRecording, settings) {
            Button(title) { window.toggle() }
            if captions.isListeningAlone { Button("Stop Captions") { captions.stopAlone() } }
            if captions.kind != nil { Button("What Did I Miss?") { window.whatDidIMiss() } }
        }

        Divider()

        if recent.isEmpty {
            Text("No dictations yet")
        } else if settings.isOn(.pillMenu) {
            Section("Recent (click to paste, Option-click to copy)") {
                ForEach(recent) { item in
                    Button {
                        MenuWords.use(item, controller: controller)
                    } label: {
                        Text(MenuWords.preview(item))
                        Text(MenuWords.detail(item))
                    }
                }
            }
            Button("Fix Last Dictation…") { FixLast.shared.open(AppModel.shared) }
        } else {
            Section("Recent, click to copy") {
                ForEach(recent) { item in
                    Button(MenuWords.preview(item)) { controller.copy(item) }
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
                places.changedCleanup(to: AppProfile.Cleanup(rawValue: value) ?? .off)
            })
        ) {
            Text("Off").tag("off")
            ForEach(AppSettings.CleanupStyle.allCases) { Text($0.title).tag($0.rawValue) }
        }
        PersonalMenu(places: places, projects: AppModel.shared.personal.projects)
        if settings.isOn(.pillMenu), !settings.isOn(.pillMicOrder) {
            Picker("Microphone", selection: $settings.microphoneUID) {
                Text("System default").tag("")
                ForEach(AudioDevices.inputs()) { Text($0.name).tag($0.uid) }
            }
        }

        Divider()

        Button("Open Sotto") { DashboardWindow.shared.show() }
        Button("Search…") { DashboardWindow.shared.show(.search) }
        Button("Settings…") { DashboardWindow.shared.show(.settings) }

        Divider()

        Button("Quit Sotto") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// The words of the menu bar menu, apart from the menu so that they can be checked.
@MainActor
enum MenuWords {
    /// New Meeting leaves the call in front. Stop Meeting shows what became of it.
    static func meeting(_ meetings: MeetingController, _ watcher: MeetingWatcher) {
        guard meetings.isRecording else { return watcher.newMeeting() }
        meetings.stop()
        watcher.showMeetings()
    }

    /// Nil when there is nothing to show or start.
    static func captions(_ captions: CaptionsController, isShown: Bool, meetings isRecording: Bool, _ settings: AppSettings) -> String? {
        if isShown { return "Hide Captions" }
        // In a call without captions the window offers to turn them on, unless all of them are switched off.
        if captions.kind != nil || (isRecording && (settings.isOn(.captions) || settings.isOn(.captionsAlone))) { return "Show Captions" }
        return !isRecording && settings.isOn(.captionsAlone) ? "Start Captions" : nil
    }

    /// "Hold Left ⌃⌥ to dictate", or that there is no shortcut.
    static func keys(_ keys: String) -> String { keys.isEmpty || keys == "No shortcut set" ? "No shortcut set" : "Hold \(keys) to dictate" }

    static func preview(_ item: Dictation) -> String {
        let text = item.deliveredText.replacingOccurrences(of: "\n", with: " ")
        return text.count > 48 ? String(text.prefix(48)) + "\u{2026}" : text
    }

    /// When and where it was said, under the text.
    static func detail(_ item: Dictation, now: Date = Date()) -> String {
        let time = now.timeIntervalSince(item.createdAt) < 86_400 && Calendar.current.isDate(item.createdAt, inSameDayAs: now)
            ? item.createdAt.formatted(date: .omitted, time: .shortened)
            : item.createdAt.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        guard let app = item.targetApp, !app.isEmpty else { return time }
        return "\(time), \(app)"
    }

    /// What the models are doing, when a dictation would not come out as usual.
    static func modelLines(_ models: ModelStatus, cleanupWanted: Bool) -> [String] {
        var lines: [String] = []
        if let line = line("Speech model", models.speech) { lines.append(line) }
        if cleanupWanted, let line = line("Cleanup model", models.polish) { lines.append(line) }
        return lines
    }

    private static func line(_ name: String, _ state: ModelState) -> String? {
        switch state {
        case .ready: return nil
        case .notDownloaded: return "\(name): not downloaded"
        case .downloading(let share): return "\(name): downloading, \(Int(share * 100))%"
        case .loading: return "\(name): loading"
        case .failed: return "\(name) did not load"
        }
    }

    /// A click pastes into the app that was in front, Option-click copies.
    static func use(_ item: Dictation, controller: DictationController, option: Bool = NSEvent.modifierFlags.contains(.option)) {
        if option { controller.copy(item) } else { controller.paste(item) }
    }
}
