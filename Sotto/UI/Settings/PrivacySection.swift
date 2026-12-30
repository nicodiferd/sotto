import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What is kept, and taking it out.
struct PrivacySection: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var controller: DictationController
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var settings: AppSettings
    /// Shown as an alert by the whole screen.
    @Binding var message: String?

    private var keep: Binding<KeepRecordings> {
        Binding(
            get: { KeepRecordings(rawValue: settings[.keepRecordings]) ?? .no },
            set: {
                settings[.keepRecordings] = $0.rawValue
                controller.sweepAudio()
            })
    }

    var body: some View {
        Section("What is kept") {
            Picker(selection: $settings.audioRetention) {
                ForEach(AppSettings.AudioRetention.allCases) { Text($0.title).tag($0) }
            } label: {
                RowLabel("Dictation recordings", help: "Audio is encrypted while it is recorded. A recording that was cancelled or failed stays for 7 days, so that it can still be transcribed from History.")
            }
            .accessibilityLabel("Dictation recordings")
            .settingsRow("audio")
            .onChange(of: settings.audioRetention) { _, _ in
                controller.sweepAudio()
                meetings.sweepAudio()
            }
            if settings.audioRetention == .untilTranscribed {
                Picker(selection: keep) {
                    ForEach(KeepRecordings.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text("Keep for replay")
                    Text(SettingsHelp.keep)
                }
                .settingsRow("keep")
            }
            LabeledContent("Encryption", value: "On, key in your Keychain")
            LabeledContent("Data folder") {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Paths.root]) }
            }
            .settingsRow("folder")
            LabeledContent {
                HStack(spacing: 8) {
                    Button("JSON\u{2026}") { export(json: true) }
                    Button("Markdown\u{2026}") { export(json: false) }
                }
                .disabled(store.items.isEmpty)
            } label: {
                RowLabel("Export history", help: "An export is plain text that anybody can read. Store it somewhere safe.")
            }
            .settingsRow("export")
        }
    }

    private func export(json: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = json ? "sotto-history.json" : "sotto-history.md"
        panel.allowedContentTypes = [json ? .json : .plainText]
        panel.message = "This export is not encrypted."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Self.exported(store.items, json: json)
            try data.write(to: url, options: .atomic)
            Paths.restrictToOwner(url)
        } catch {
            message = error.localizedDescription
        }
    }

    /// The history as plain text. What was delivered before a correction is in it too.
    static func exported(_ all: [Dictation], json: Bool) throws -> Data {
        let items = all.filter { !$0.unreadable && !$0.rawText.isEmpty }
        guard json else {
            var text = "# Sotto history\n"
            for item in items {
                text += "\n## \(item.createdAt.formatted(date: .abbreviated, time: .shortened))\n\n"
                if ThreeTexts.hasChanges(item) {
                    text += "\(item.deliveredText)\n\n"
                    if let sent = item.sentText, sent != item.rawText { text += "**Delivered:** \(sent)\n\n" }
                    text += "**Original:** \(item.rawText)\n"
                } else {
                    text += "\(item.rawText)\n"
                }
            }
            return Data(text.utf8)
        }
        let rows = items.map { item -> [String: Any] in
            var row: [String: Any] = [
                "id": item.id,
                "createdAt": item.createdAt.exportStamp,
                "durationSeconds": item.duration,
                "original": item.rawText,
            ]
            if let clean = item.cleanText { row["corrected"] = clean }
            if let sent = item.sentText { row["delivered"] = sent }
            if let app = item.targetApp { row["app"] = app }
            return row
        }
        return try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
    }
}
