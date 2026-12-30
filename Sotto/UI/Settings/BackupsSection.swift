import AppKit
import SwiftUI

/// Backups, going back, and the recovery key.
struct BackupsSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var backups: BackupService
    /// Shown as an alert by the whole screen.
    @Binding var message: String?
    @State private var deletingOlder: String?
    @State private var confirmShowKey = false
    @State private var showKey = false
    @State private var showImportKey = false
    @State private var importKeyText = ""
    @State private var restoreTarget: BackupService.Snapshot?

    var body: some View {
        Section("Backups") {
            SwitchRow(
                "Back up automatically",
                help: "Backups hold encrypted text only. To read them on another Mac, or after erasing this one, you need the recovery key. Save it in your password manager.",
                isOn: $settings.backupsEnabled
            )
            .settingsRow("backups")
            LabeledContent("Folder") {
                HStack(spacing: 8) {
                    Text((settings.backupFolder.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        // A width of its own: left to its length, a long path pushes the row onto two lines.
                        .frame(width: 240, alignment: .trailing)
                        .help(settings.backupFolder.path)
                    Button("Change\u{2026}") { chooseBackupFolder() }.disabled(Practice.isOn).fixedSize()
                    Button("Show") {
                        try? Paths.ensureDirectory(settings.backupFolder)
                        NSWorkspace.shared.activateFileViewerSelecting([settings.backupFolder])
                    }
                    .fixedSize()
                }
            }
            Stepper("Keep the newest \(counted(settings.backupKeepCount, "backup"))", value: $settings.backupKeepCount, in: 3...200)
            LabeledContent {
                HStack(spacing: 8) {
                    if backups.isRunning { ProgressView().controlSize(.small) }
                    Text(backups.lastBackup.map { $0.relativeDescription } ?? "None yet")
                        .foregroundStyle(.secondary)
                    Button("Back Up Now") {
                        Task { if await backups.backUp() == nil { message = backups.lastError ?? "The backup failed." } }
                    }
                    .disabled(backups.isRunning || (store.items.isEmpty && store.meetings.isEmpty))
                }
            } label: {
                Text("Last backup")
                if let line = backups.goesBack { Text(line) }
            }
            if !backups.restorable.isEmpty {
                Picker("Restore from", selection: $restoreTarget) {
                    Text("Choose a backup").tag(BackupService.Snapshot?.none)
                    ForEach(backups.restorable) { snapshot in
                        Text(snapshot.title)
                            .tag(BackupService.Snapshot?.some(snapshot))
                    }
                }
                .settingsRow("restore")
                if let target = restoreTarget {
                    Button("Restore This Backup") { restore(target) }
                        .disabled(meetings.isBusy)
                        .help(meetings.isBusy ? "Wait until the meeting is finished" : "Replaces the history with this backup")
                }
            }
            if let problem = store.copyProblem {
                LabeledContent {
                    Button("Try Again") { if !store.finishUpgrade() { message = store.copyProblem } }
                } label: {
                    WarningLabel("No copy from before 4.0 yet")
                    Text("What only this version knows is in memory, and lost when you quit, until there is one. \(problem)")
                }
            }
            ForEach(BackupService.olderVersions) { older in
                if let url = backups.snapshot(older) { copy(older, url) }
            }
            LabeledContent("Recovery key") {
                HStack(spacing: 8) {
                    Button("Show\u{2026}") { confirmShowKey = true }
                        .sheet(isPresented: $showKey) { recoveryKeySheet }
                    Button("Import\u{2026}") { showImportKey = true }
                        .sheet(isPresented: $showImportKey) { importKeySheet }
                }
            }
            .settingsRow("recoveryKey")
            WordsRows()
            if backups.hasNoCopyFromBefore4, !settings[.knowsOfNoCopy] {
                LabeledContent {
                    Button("OK") { settings[.knowsOfNoCopy] = true }
                } label: {
                    Text("There is no copy of your history from before 4.0. Everything is still here.")
                }
                .settingsRow("before4")
            }
        }
        .confirmationDialog("Show the recovery key?", isPresented: $confirmShowKey) {
            Button("Show Key") { showKey = true }
        } message: {
            Text("Anyone with this key and your backup files can read your dictation history. Make sure nobody can see your screen.")
        }
    }

    private func copy(_ older: BackupService.Older, _ url: URL) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("Delete\u{2026}") { deletingOlder = older.version }
                    .confirmationDialog(
                        "Delete the copy from before \(older.shown)?", isPresented: Binding(get: { deletingOlder == older.version }, set: { if !$0 { deletingOlder = nil } })
                    ) {
                        Button("Delete", role: .destructive) { backups.deleteOlderSnapshot(older) }
                    } message: {
                        Text("It is the only one, and what going back to \(older.shownBack) needs.")
                    }
            }
        } label: {
            Text("Copy from before \(older.shown)")
            Text(older.version == BackupService.before4.version ? SettingsHelp.before4 : SettingsHelp.older)
        }
    }

    private var recoveryKeySheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recovery key").font(.title2.weight(.semibold))
            Text("Store this in your password manager. It is never shown unless you ask.")
                .foregroundStyle(Theme.quiet)
            Text(model.vault.recoveryKey)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Copy") { OutputService.copy(model.vault.recoveryKey) }
                Spacer()
                Button("Done") { showKey = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private var importKeySheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import a recovery key").font(.title2.weight(.semibold))
            Text("Use this before restoring a backup made on another Mac. History encrypted with the current key will become unreadable until you import that key again, so save the current key first. Sotto quits after importing.")
                .foregroundStyle(Theme.quiet)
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
        .frame(width: 480)
    }

    private func importKey() {
        do {
            try Vault.importRecoveryKey(importKeyText)
            importKeyText = ""
            AppDelegate.isDecided = true
            NSApp.terminate(nil)
        } catch {
            message = error.localizedDescription
        }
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
            let kept = try backups.restore(snapshot.url)
            restoreTarget = nil
            message = "Restored \(counted(store.items.count - kept, "dictation")). Your earlier history is in the list above as \u{201C}Before the restore\u{201D}."
                + (kept > 0 ? " \(counted(kept, "recording")) from after this backup \(kept == 1 ? "is" : "are") still in History, to be transcribed again." : "")
        } catch {
            message = error.localizedDescription
        }
    }
}
