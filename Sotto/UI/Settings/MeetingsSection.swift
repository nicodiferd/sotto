import AppKit
import SwiftUI

/// Offers, speakers, notes and copies of meetings.
struct MeetingsSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var settings: AppSettings
    /// Shown as an alert by the whole screen.
    @Binding var message: String?
    @State private var readingAloud = false

    var body: some View {
        Section("Calls") {
            SwitchRow(
                "Offer to record when a call starts", caption: SettingsHelp.offer,
                help: "A small panel appears when Zoom, Teams, Discord, Slack, FaceTime, another call app or a call in a browser starts using the microphone.",
                isOn: $settings.meetingPromptEnabled
            )
            .settingsRow("offer")
            if !settings.meetingPromptMutedApps.isEmpty {
                LabeledContent("Never offered for") {
                    HStack(spacing: 8) {
                        Text(settings.meetingPromptMutedApps.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1)
                        Button("Reset") { settings.meetingPromptMutedApps = [] }
                    }
                }
            }
            SwitchRow(
                "Use my calendar", caption: SettingsHelp.calendar,
                help: "Read on this Mac only. Also offers to record a minute before a meeting that has a call link.",
                isOn: $settings.meetingCalendarEnabled
            )
            .settingsRow("calendar")
            .onChange(of: settings.meetingCalendarEnabled) { _, enabled in
                guard enabled, !model.watcher.calendarAllowed else { return }
                Task {
                    if !(await model.watcher.requestCalendar()) {
                        settings.meetingCalendarEnabled = false
                        message = "Calendar access was not given. You can allow it in System Settings, Privacy & Security, Calendars."
                    }
                }
            }
            SwitchRow(
                "Remove echo on speaker calls",
                help: "What the Mac plays is removed from your microphone, so the others\u{2019} words are not labelled as yours. Turn it off if your side sounds cut off.",
                isOn: $settings.meetingEchoCancellation
            )
            .settingsRow("echo")
        }
        Section("Speakers and notes") {
            LabeledContent {
                TextField("Your name in notes", text: $settings.meetingName, prompt: Text("Me"))
                    .labelsHidden()
                    .frame(maxWidth: 200)
            } label: {
                RowLabel("Your name in notes", help: "Notes use this name for what you said and for your tasks. The transcript always says Me.")
            }
            .settingsRow("name")
            SwitchRow(
                "Learn my voice from my dictations", caption: SettingsHelp.voice,
                help: "Also when others share your microphone. Only numbers that describe the voice are kept, encrypted, on this Mac.",
                isOn: $settings.learnOwnVoice
            )
            .settingsRow("voice")
            LabeledContent("My voice") {
                HStack(spacing: 8) {
                    Text(ownVoice).foregroundStyle(.secondary)
                    Button("Teach My Voice\u{2026}") { readingAloud = true }
                        .help("Read a short text aloud, about 20 seconds")
                        .sheet(isPresented: $readingAloud) { ReadAloudSheet() }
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
            SwitchRow(
                "Name speakers during a meeting",
                help: "Names appear while people talk. Otherwise speakers are named when the meeting ends. A dictation goes first, and so does battery life in Low Power Mode.",
                isOn: $settings.liveNames
            )
            .settingsRow("liveNames")
            NotesModelRow(message: $message)
        }
        Section("Recordings") {
            Picker(selection: $settings.meetingAudioRetention) {
                ForEach(AppSettings.MeetingAudioRetention.allCases) { Text($0.title).tag($0) }
            } label: {
                RowLabel("Meeting recordings", help: "While a recording is kept, its speakers can be identified again.")
            }
            .accessibilityLabel("Meeting recordings")
            .settingsRow("meetingAudio")
            .onChange(of: settings.meetingAudioRetention) { _, _ in meetings.sweepAudio() }
            LabeledContent {
                HStack(spacing: 8) {
                    Text(settings.meetingExportFolderPath.isEmpty
                        ? "Off" : (settings.meetingExportFolderPath as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose\u{2026}") { chooseMeetingFolder() }.fixedSize()
                    if !settings.meetingExportFolderPath.isEmpty {
                        Button("Turn Off") { settings.meetingExportFolderPath = "" }.fixedSize()
                    }
                }
            } label: {
                RowLabel("Save each meeting as Markdown", help: "A Markdown copy is a plain, unencrypted file that other apps and AI assistants can read. Choose a folder only if you want that.")
            }
            .settingsRow("markdown")
        }
    }

    private var ownVoice: String {
        if store.ownerVoice.profile != nil { return "Known" }
        let count = store.ownerVoice.samples.count
        return count == 0 ? "Not known yet" : "Learning, \(counted(count, "dictation")) so far"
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
}

/// Which model writes the notes. A bigger one is only downloaded when asked
/// for, and only loaded while it writes.
private struct NotesModelRow: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var meetings: MeetingController
    @Binding var message: String?
    @State private var progress: Double?

    /// One that is no choice any more is the same as none.
    private var id: String { NotesModel.choice(settings[.notesModel])?.id ?? "" }

    var body: some View {
        Picker(selection: Binding(get: { id }, set: { settings.chooseNotesModel($0) })) {
            Text("Same as cleanup").tag("")
            // One that is on the disk says so, in place of a second button to choose it.
            ForEach(NotesModel.choices) { Text(NotesModel.isOnDisk($0.id) ? "\($0.title), downloaded" : $0.title).tag($0.id) }
        } label: {
            RowLabel("Notes model", help: "With the 26B, notes have fewer lines and far more of them are right. It takes one to two minutes for an hour of talk. When memory is short or a call is running, the cleanup model writes a draft, and better notes follow.")
        }
        .accessibilityLabel("Notes model")
        .settingsRow("notesModel")
        .disabled(progress != nil)
        if let choice = NotesModel.choice(id), !NotesModel.isOnDisk(id) {
            LabeledContent("Not downloaded yet") {
                if let progress {
                    ProgressView(value: progress).frame(width: 140)
                } else {
                    Button("Download \(Int(choice.size.rounded())) GB") { download() }
                }
            }
        }
    }

    private func download() {
        let id = id
        progress = 0
        Task {
            do {
                try await meetings.notesModel.download(id) { fraction in Task { @MainActor in if progress != nil { progress = fraction } } }
                settings.chooseNotesModel(id)
            } catch {
                message = ModelTrouble.sentence(error, .notes)
            }
            progress = nil
        }
    }
}
