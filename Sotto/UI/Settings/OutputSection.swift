import AppKit
import ServiceManagement
import SwiftUI

/// Where finished text goes, and what Sotto does around the cursor: the
/// clipboard, which apps it never reads, and where "send it" sends.
struct OutputSection: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var permissions: Permissions
    /// For pictures of a state this Mac is not in.
    var isLimited: Bool?

    var body: some View {
        Section {
            Toggle(isOn: $settings.autoPaste) {
                Text("Paste into the app I am using")
                Text(SettingsHelp.paste)
            }
            .settingsRow("paste")
            if settings.autoPaste && !permissions.accessibility {
                HStack {
                    WarningLabel("Accessibility access is needed to paste", symbol: "exclamationmark.circle.fill")
                    Spacer(minLength: 12)
                    Button("Allow") { OutputService.requestAccessibility() }
                }
            }
            if isLimited ?? permissions.isLimitedToChosenApps {
                Label {
                    Text("macOS lets Sotto type only in the apps you picked")
                    Text("Other apps get the text on the clipboard, and Left Control + Left Option may not start a dictation there. The custom shortcut above works everywhere.")
                } icon: {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.warning)
                }
            }
            if settings.isOn(.cursorLanding) {
                Picker("Clipboard after pasting", selection: settings.binding(.afterPaste)) {
                    ForEach(AfterPaste.allCases) { Text($0.title).tag($0) }
                }
                if settings[.afterPaste] == .putBack, !Practice.isOn, !ClipboardSnapshot.mayRead(.general) {
                    LabeledContent {
                        Button("Open Settings") { OutputService.openPasteboardSettings() }
                    } label: {
                        Text("macOS asks before Sotto may read the clipboard")
                        Text("Until you allow it, the dictation stays on the clipboard.")
                    }
                }
            }
            if settings.isOn(.cursorContext) { AppList(title: "Never read text in", key: .neverReadApps) }
            if settings.isOn(.cursorSendWords) { AppList(title: "\u{201C}Send it\u{201D} sends in", key: .sendWordsApps).settingsRow("cursor") }
        } header: {
            Text("Pasting")
        } footer: {
            if let footer = Self.footer(settings) { Text(footer) }
        }
    }
}

extension OutputSection {
    /// What Sotto reads in other apps, and what of it is kept: exactly, for every way the switches can stand.
    static func footer(_ settings: AppSettings) -> String? {
        var lines: [String] = []
        if settings.isOn(.cursorContext) {
            lines.append(settings.isOn(.cursorLearn)
                ? "Sotto reads the field you dictate into, to fit the text, spell names and learn from your fixes. Only the words you fix are saved."
                : "Sotto reads the field you dictate into, to fit the text and spell names. Nothing it reads is saved.")
        }
        if settings.isOn(.editByVoice) { lines.append("Text you replace by voice is kept in History.") }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}

/// Apps by bundle id, added from the ones that are open.
private struct AppList: View {
    @EnvironmentObject private var settings: AppSettings
    let title: String
    let key: SettingKey<[String]>

    var body: some View {
        // Only apps that are on this Mac: the list knows many password managers.
        let known = settings[key].compactMap { id in name(id).map { (id: id, name: $0) } }.sorted { $0.name < $1.name }
        LabeledContent(title) {
            Menu(known.isEmpty ? "No apps" : known.count == 1 ? known[0].name : "\(known.count) apps") {
                ForEach(known, id: \.id) { app in
                    Button("Remove \(app.name)") { settings[key].removeAll { $0 == app.id } }
                }
                if !known.isEmpty { Divider() }
                Section("Add an open app") {
                    ForEach(open.filter { app in !settings[key].contains(app.id) }, id: \.id) { app in
                        Button(app.name) { settings[key].append(app.id) }
                    }
                }
            }
            .fixedSize()
        }
    }

    private func name(_ id: String) -> String? {
        // The pictures of the self test show nothing about this Mac.
        if AppModel.isSelfTest { return ["com.apple.Passwords": "Passwords", "com.example.chat": "Chat"][id] }
        if Practice.isOn { return id == "com.apple.Passwords" ? "Passwords" : open.first { $0.id == id }?.name }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
    }

    private var open: [(id: String, name: String)] {
        // What is open on this Mac is not the practice copy's business.
        if Practice.isOn { return [("com.apple.mail", "Mail"), ("com.apple.Notes", "Notes")] }
        guard !AppModel.isSelfTest else { return [] }
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier, let name = app.localizedName, id != Bundle.main.bundleIdentifier else { return nil }
            return (id, name)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Opening with the Mac.
struct LoginSection: View {
    /// Shown as an alert by the whole screen.
    @Binding var message: String?
    @State private var launchAtLogin = !Practice.isOn && SMAppService.mainApp.status == .enabled

    var body: some View {
        Section {
            Toggle("Open Sotto at login", isOn: $launchAtLogin)
                .settingsRow("login")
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
}
