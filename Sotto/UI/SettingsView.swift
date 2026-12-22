import AppKit
import KeyboardShortcuts
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var controller: DictationController
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus
    @EnvironmentObject private var permissions: Permissions
    @EnvironmentObject private var backups: BackupService
    @EnvironmentObject private var navigation: DashboardNavigation

    @State private var launchAtLogin = !Practice.isOn && SMAppService.mainApp.status == .enabled
    @State private var confirmDeleteOlder = false
    @State private var confirmDeleteAll = false
    @State private var confirmShowKey = false
    @State private var showKey = false
    @State private var showImportKey = false
    @State private var importKeyText = ""
    @State private var restoreTarget: BackupService.Snapshot?
    @State private var message: String?
    @State private var readingAloud = false
    @State private var microphones: [AudioDevices.Input] = []
    @State private var mediaPermission: [String: MediaPauser.Permission] = [:]

    var body: some View {
        Form {
            shortcutSection
            microphoneSection
            outputSection
            whileDictatingSection
            dictionarySection
            cleanupSection
            meetingsSection
            privacySection
            backupSection
            dangerSection
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .alert("Sotto", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .sheet(isPresented: $showKey) { recoveryKeySheet }
        .sheet(isPresented: $readingAloud) { ReadAloudSheet() }
        .sheet(isPresented: $showImportKey) { importKeySheet }
    }

    // MARK: Shortcut

    private var shortcutSection: some View {
        Section("Shortcut") {
            Toggle(isOn: $settings.modifierChordEnabled) {
                Text("Dictate with Left Control + Left Option")
                Text(
                    permissions.accessibility
                        ? "Uses the two keys on the left side only. Other shortcuts that start with them still work."
                        : "Needs Accessibility access, the same permission as pasting."
                )
            }
            if !Practice.isOn { KeyboardShortcuts.Recorder("Dictate, custom shortcut", name: .dictate) }
            LabeledContent("Hold") { Text("Records while held, finishes when you let go") }
            LabeledContent("Tap twice") { Text("Records hands-free, one more tap finishes") }
            if !Practice.isOn { KeyboardShortcuts.Recorder("Paste last dictation", name: .pasteLast) }
            LabeledContent("Cancel a recording", value: "Escape")
            Toggle("Play start and stop sounds", isOn: $settings.playSounds)
            Toggle("Open Sotto at login", isOn: $launchAtLogin)
                .disabled(Practice.isOn)
                .onChange(of: launchAtLogin) { _, enabled in
                    do {
                        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch {
                        message = "Could not change the login item: \(error.localizedDescription)"
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
        }
    }

    // MARK: Microphone

    private var microphoneSection: some View {
        Section {
            Picker("Microphone", selection: $settings.microphoneUID) {
                Text("System default").tag("")
                ForEach(microphones) { Text($0.name).tag($0.uid) }
                if !settings.microphoneUID.isEmpty, !microphones.contains(where: { $0.uid == settings.microphoneUID }) {
                    Text("Not connected").tag(settings.microphoneUID)
                }
            }
        } footer: {
            Text("Used for dictation and meetings. If the chosen microphone is not connected, the system default is used.")
        }
        .onAppear { microphones = AudioDevices.inputs() }
    }

    // MARK: Output

    private var outputSection: some View {
        Section {
            Toggle("Paste into the app I am using", isOn: $settings.autoPaste)
            if settings.autoPaste && !permissions.accessibility {
                HStack {
                    Label("Accessibility access is needed to paste", systemImage: "exclamationmark.circle")
                        .foregroundStyle(Theme.warning)
                    Spacer()
                    Button("Allow") { OutputService.requestAccessibility() }
                }
            }
        } header: {
            Text("Output")
        } footer: {
            Text("Finished text is always copied to the clipboard. Pasting is an extra step on top.")
        }
    }

    // MARK: While dictating

    private var whileDictatingSection: some View {
        Section {
            Toggle(isOn: $settings.pauseMediaWhileDictating) {
                Text("Pause Spotify and Music while I dictate")
                Text("Only a player that is playing is paused, and it resumes when you stop talking.")
            }
            .onChange(of: settings.pauseMediaWhileDictating) { _, enabled in
                if enabled { checkMediaPermission() }
            }
            if settings.pauseMediaWhileDictating {
                LabeledContent("Permission") {
                    HStack {
                        Text(mediaPermissionSummary)
                            .foregroundStyle(mediaPermission.values.contains(.denied) ? Theme.warning : .secondary)
                        Button("Check") { checkMediaPermission() }
                        if mediaPermission.values.contains(.denied) {
                            Button("Open Settings") { OutputService.openAutomationSettings() }
                        }
                    }
                }
            }
        } header: {
            Text("While dictating")
        } footer: {
            Text("macOS asks once to let Sotto control each player. Open Spotify or Music, then click Check to answer that now instead of during a dictation.")
        }
    }

    private var mediaPermissionSummary: String {
        guard !mediaPermission.isEmpty else { return "Not checked yet" }
        return MediaPauser.players.map { player in
            let state: String
            switch mediaPermission[player.name] ?? .notRunning {
            case .allowed: state = "allowed"
            case .denied: state = "not allowed"
            case .notAsked: state = "not asked yet"
            case .notRunning: state = "not open"
            }
            return "\(player.name) \(state)"
        }
        .joined(separator: ", ")
    }

    private func checkMediaPermission() {
        controller.requestMediaPermission { result in mediaPermission = result }
    }

    // MARK: Dictionary

    private var dictionarySection: some View {
        Section {
            Toggle(isOn: $settings.vocabularyBoost) {
                Text("Listen for my dictionary words while transcribing")
                Text("Uses a second small speech model (about 100 MB, downloaded once from Hugging Face, runs on this Mac).")
            }
            LabeledContent("Directory") {
                HStack {
                    Text("\(store.terms.filter(\.enabled).count) words").foregroundStyle(.secondary)
                    Button("Open Directory") { navigation.tab = .dictionary }
                }
            }
        } header: {
            Text("Directory")
        } footer: {
            Text("Misheard spellings in your dictionary are always fixed after transcription, and the cleanup model is told how to spell the words a dictation mentions. The original transcript is kept unchanged.")
        }
    }

    // MARK: Cleanup

    private var cleanupSection: some View {
        Section {
            Picker("Cleanup", selection: cleanupChoice) {
                Text("Off").tag("off")
                ForEach(AppSettings.CleanupStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Text(settings.cleanupEnabled ? settings.cleanupStyle.summary : "Dictations are delivered exactly as heard.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if settings.cleanupEnabled {
                Picker("Model", selection: $settings.polishModelID) {
                    ForEach(AppSettings.polishModels) { Text($0.title).tag($0.id) }
                }
                .onChange(of: settings.polishModelID) { _, id in
                    Task {
                        await model.unloadPolishModel()
                        if settings.isPolishModelDownloaded(id) { await model.loadPolishModel() }
                    }
                }
                .disabled(models.polish.isBusy)
                LabeledContent("Status") { polishStatus }
            }
            LabeledContent("Speech model") { speechStatus }
        } header: {
            Text("Cleanup and models")
        } footer: {
            Text("Both models run on this Mac. They are downloaded once from Hugging Face and nothing you say is sent anywhere. The original transcript is always kept next to the corrected one.")
        }
    }

    /// Off, Tidy or Rewrite as one choice.
    private var cleanupChoice: Binding<String> {
        Binding(
            get: { settings.cleanupEnabled ? settings.cleanupStyle.rawValue : "off" },
            set: { value in
                if let style = AppSettings.CleanupStyle(rawValue: value) {
                    settings.cleanupStyle = style
                    settings.cleanupEnabled = true
                } else {
                    settings.cleanupEnabled = false
                }
            })
    }

    @ViewBuilder private var polishStatus: some View {
        switch models.polish {
        case .ready: Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
        case .notDownloaded: Button("Download") { Task { await model.loadPolishModel() } }
        case .downloading(let fraction): ProgressView(value: fraction).frame(width: 140)
        case .loading: Text("Loading").foregroundStyle(.secondary)
        case .failed(let error):
            HStack {
                Text(error).foregroundStyle(Theme.warning).lineLimit(2)
                Button("Retry") { Task { await model.loadPolishModel() } }
            }
        }
    }

    @ViewBuilder private var speechStatus: some View {
        switch models.speech {
        case .ready: Label("Parakeet v3 ready", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
        case .notDownloaded: Button("Download") { Task { await model.loadSpeechModel() } }
        case .downloading(let fraction): ProgressView(value: fraction).frame(width: 140)
        case .loading: Text("Loading").foregroundStyle(.secondary)
        case .failed(let error):
            HStack {
                Text(error).foregroundStyle(Theme.warning).lineLimit(2)
                Button("Retry") { Task { await model.loadSpeechModel() } }
            }
        }
    }

    // MARK: Privacy

    private var meetingsSection: some View {
        Section {
            TextField("Your name in notes", text: $settings.meetingName, prompt: Text("Me"))
            Toggle(isOn: $settings.meetingPromptEnabled) {
                Text("Offer to record when a call starts")
                Text("A small panel appears when Zoom, Teams, Discord, Slack, FaceTime, another call app or a browser call starts using the microphone. Sotto never records on its own.")
            }
            if !settings.meetingPromptMutedApps.isEmpty {
                LabeledContent("Never offered for") {
                    HStack {
                        Text(settings.meetingPromptMutedApps.joined(separator: ", ")).foregroundStyle(.secondary)
                        Button("Reset") { settings.meetingPromptMutedApps = [] }
                    }
                }
            }
            Toggle(isOn: $settings.meetingCalendarEnabled) {
                Text("Use my calendar")
                Text("Fills in the meeting's title and attendees, and offers to record a minute before a meeting with a call link. Read on this Mac only.")
            }
            .onChange(of: settings.meetingCalendarEnabled) { _, enabled in
                guard enabled, !model.watcher.calendarAllowed else { return }
                Task {
                    if !(await model.watcher.requestCalendar()) {
                        settings.meetingCalendarEnabled = false
                        message = "Calendar access was not given. You can allow it in System Settings, Privacy & Security, Calendars."
                    }
                }
            }
            Toggle(isOn: $settings.meetingEchoCancellation) {
                Text("Keep the call out of my microphone")
                Text("For calls on speakers: what the Mac plays is removed from your microphone, so the others' words are not labelled as yours. Turn it off if your side sounds cut off.")
            }
            Toggle(isOn: $settings.learnOwnVoice) {
                Text("Learn my voice from my dictations")
                Text("Lets a meeting tell which voice is yours, also when others share your microphone. Only numbers that describe the voice are kept, encrypted, on this Mac.")
            }
            LabeledContent("My voice") {
                HStack {
                    Text(ownVoice).foregroundStyle(.secondary)
                    Button("Read a Short Text\u{2026}") { readingAloud = true }
                        .help("Teaches Sotto your voice right away, in about 20 seconds")
                    if !store.ownerVoice.samples.isEmpty {
                        Button("Forget") {
                            // Left on, the next dictation would teach it again.
                            settings.learnOwnVoice = false
                            store.forgetOwnerVoice()
                        }
                        .help("Stops learning from your dictations. " + BackupService.voiceStays)
                    }
                }
            }
            Toggle(isOn: $settings.liveNames) {
                Text("Name voices during a meeting")
                Text("Names appear while people talk. A dictation goes first, and so does battery life in Low Power Mode. Without this, voices are named when the meeting ends.")
            }
            Picker(selection: $settings.meetingAudioRetention) {
                ForEach(AppSettings.MeetingAudioRetention.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Meeting recordings")
                Text("While a recording is kept, its voices can be told apart again.")
            }
            .onChange(of: settings.meetingAudioRetention) { _, _ in meetings.sweepAudio() }
            LabeledContent("Save each meeting as Markdown") {
                HStack {
                    Text(settings.meetingExportFolderPath.isEmpty
                        ? "Off" : (settings.meetingExportFolderPath as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") { chooseMeetingFolder() }
                    if !settings.meetingExportFolderPath.isEmpty {
                        Button("Turn Off") { settings.meetingExportFolderPath = "" }
                    }
                }
            }
        } header: {
            Text("Meetings")
        } footer: {
            Text("Meeting notes use this name for what you said and for your action items. The transcript always labels you Me. A Markdown copy is a plain, unencrypted file that other apps and AI assistants can read: choose a folder only if you want that.")
        }
    }

    private var ownVoice: String {
        if store.ownerVoice.profile != nil { return "Known" }
        let count = store.ownerVoice.samples.count
        return count == 0 ? "Not known yet" : "Learning, \(count) \(count == 1 ? "dictation" : "dictations") so far"
    }

    private var privacySection: some View {
        Section {
            Picker("Audio recordings", selection: $settings.audioRetention) {
                ForEach(AppSettings.AudioRetention.allCases) { Text($0.title).tag($0) }
            }
            .onChange(of: settings.audioRetention) { _, _ in
                controller.sweepAudio()
                meetings.sweepAudio()
            }
            LabeledContent("Encryption", value: "AES-256, key in your Keychain")
            LabeledContent("Data folder") {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Paths.root]) }
            }
            LabeledContent("Export history") {
                HStack {
                    Button("JSON…") { export(json: true) }
                    Button("Markdown…") { export(json: false) }
                }
                .disabled(store.items.isEmpty)
            }
        } header: {
            Text("Privacy")
        } footer: {
            Text("Audio is encrypted while it is recorded. Cancelled or failed recordings keep their audio for 7 days so they can be transcribed from History. Exports are plain text: store them somewhere safe.")
        }
    }

    // MARK: Backups

    private var backupSection: some View {
        Section {
            Toggle("Back up automatically", isOn: $settings.backupsEnabled)
            LabeledContent("Folder") {
                HStack {
                    Text(settings.backupFolder.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button("Change…") { chooseBackupFolder() }.disabled(Practice.isOn)
                    Button("Show") {
                        try? Paths.ensureDirectory(settings.backupFolder)
                        NSWorkspace.shared.activateFileViewerSelecting([settings.backupFolder])
                    }
                }
            }
            Stepper("Keep the newest \(settings.backupKeepCount) snapshots", value: $settings.backupKeepCount, in: 3...200)
            LabeledContent("Last backup") {
                HStack {
                    Text(backups.lastBackup.map { $0.relativeDescription } ?? "None yet")
                        .foregroundStyle(.secondary)
                    Button("Back Up Now") {
                        if backups.backupNow() == nil { message = backups.lastError ?? "The backup failed." }
                    }
                    .disabled(store.items.isEmpty)
                }
            }
            if !backups.snapshots.isEmpty {
                Picker("Restore from", selection: $restoreTarget) {
                    Text("Choose a snapshot").tag(BackupService.Snapshot?.none)
                    ForEach(backups.snapshots.prefix(30)) { snapshot in
                        Text(snapshot.date.formatted(date: .abbreviated, time: .standard))
                            .tag(BackupService.Snapshot?.some(snapshot))
                    }
                }
                if let target = restoreTarget {
                    Button("Restore This Snapshot") { restore(target) }
                        .disabled(meetings.isBusy)
                        .help(meetings.isBusy ? "Wait until the meeting is finished" : "Replaces the history with this snapshot")
                }
            }
            if let older = backups.olderSnapshot {
                LabeledContent {
                    HStack {
                        Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([older]) }
                        Button("Delete…") { confirmDeleteOlder = true }
                            .confirmationDialog("Delete the copy from before 0.3.0?", isPresented: $confirmDeleteOlder) {
                                Button("Delete", role: .destructive) { backups.deleteOlderSnapshot() }
                            } message: {
                                Text("It is the only one, and what going back to 0.2.0 needs.")
                            }
                    }
                } label: {
                    Text("Copy from before 0.3.0")
                    Text("Your history as the version before left it. It stays until you delete it.")
                }
            }
            LabeledContent("Recovery key") {
                HStack {
                    Button("Show…") { confirmShowKey = true }
                    Button("Import…") { showImportKey = true }
                }
            }
        } header: {
            Text("Backups")
        } footer: {
            Text("Snapshots contain encrypted text only. To read them on another Mac, or after erasing this one, you need the recovery key. Save it in your password manager.")
        }
        .confirmationDialog("Show the recovery key?", isPresented: $confirmShowKey) {
            Button("Show Key") { showKey = true }
        } message: {
            Text("Anyone with this key and your backup files can read your dictation history. Make sure nobody can see your screen.")
        }
    }

    // MARK: Danger

    private var dangerSection: some View {
        Section {
            Button("Delete All Data…", role: .destructive) { confirmDeleteAll = true }
                .confirmationDialog("Delete everything Sotto has stored?", isPresented: $confirmDeleteAll) {
                    Button("Delete Everything and Quit", role: .destructive) { model.deleteEverything() }
                } message: {
                    Text(meetings.deleteAllMessage)
                }
        } footer: {
            Text("\(store.items.count) dictations stored.")
        }
    }

    // MARK: Sheets

    private var recoveryKeySheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recovery key").font(.title2.weight(.semibold))
            Text("Store this in your password manager. It is never shown unless you ask.")
                .foregroundStyle(.secondary)
            Text(model.vault.recoveryKey)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Copy") { OutputService.copy(model.vault.recoveryKey) }
                Spacer()
                Button("Done") { showKey = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var importKeySheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import a recovery key").font(.title2.weight(.semibold))
            Text("Use this before restoring a backup made on another Mac. History encrypted with the current key will become unreadable until you import that key again, so save the current key first. Sotto quits after importing.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Recovery key", text: $importKeyText)
            HStack {
                Button("Cancel") {
                    importKeyText = ""
                    showImportKey = false
                }
                Spacer()
                Button("Import and Quit") { importKey() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(importKeyText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    // MARK: Actions

    private func importKey() {
        do {
            try Vault.importRecoveryKey(importKeyText)
            importKeyText = ""
            NSApp.terminate(nil)
        } catch {
            message = error.localizedDescription
        }
    }

    private func chooseMeetingFolder() {
        // The practice copy has one folder to choose, its own.
        if Practice.isOn { return settings.meetingExportFolderPath = Paths.root.appendingPathComponent("markdown").path }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Meetings Here"
        if panel.runModal() == .OK, let url = panel.url { settings.meetingExportFolderPath = url.path }
    }

    private func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        if panel.runModal() == .OK, let url = panel.url {
            settings.backupFolderPath = url.path
            backups.refresh()
        }
    }

    private func restore(_ snapshot: BackupService.Snapshot) {
        do {
            try backups.restore(snapshot.url)
            restoreTarget = nil
            message = "Restored \(store.items.count) dictations. Your previous history was saved as a pre-restore snapshot in the backup folder."
        } catch {
            message = error.localizedDescription
        }
    }

    private func export(json: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = json ? "sotto-history.json" : "sotto-history.md"
        panel.allowedContentTypes = [json ? .json : .plainText]
        panel.message = "This export is not encrypted."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let items = store.items.filter { !$0.unreadable && !$0.rawText.isEmpty }
        do {
            let data: Data
            if json {
                let rows = items.map { item -> [String: Any] in
                    var row: [String: Any] = [
                        "id": item.id,
                        "createdAt": item.createdAt.exportStamp,
                        "durationSeconds": item.duration,
                        "original": item.rawText,
                    ]
                    if let clean = item.cleanText { row["corrected"] = clean }
                    if let app = item.targetApp { row["app"] = app }
                    return row
                }
                data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
            } else {
                var text = "# Sotto history\n"
                for item in items {
                    text += "\n## \(item.createdAt.formatted(date: .abbreviated, time: .shortened))\n\n"
                    if let clean = item.cleanText {
                        text += "\(clean)\n\n**Original:** \(item.rawText)\n"
                    } else {
                        text += "\(item.rawText)\n"
                    }
                }
                data = Data(text.utf8)
            }
            try data.write(to: url, options: .atomic)
            Paths.restrictToOwner(url)
        } catch {
            message = error.localizedDescription
        }
    }
}
