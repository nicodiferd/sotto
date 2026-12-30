import SwiftUI

/// Listening for Directory words, finding new ones, and the project.
struct DirectorySection: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section {
            SwitchRow(
                "Listen for Directory words", caption: settings.isOn(.names) ? SettingsHelp.boost : SettingsHelp.boostBefore,
                help: "Misheard spellings in your Directory are always fixed after transcription, and cleanup is told how to spell the words a dictation mentions. What was heard is kept unchanged.",
                isOn: $settings.vocabularyBoost
            )
            .settingsRow("boost")
            if settings.isOn(.teach), !Practice.isOn {
                ShortcutRow(.teach)
            }
            if settings.isOn(.quietLearning) {
                SwitchRow(
                    "Find new words in Wispr Flow and Claude Code", caption: "Once a day, read only. New words wait for your yes.",
                    help: "A name from your current project that you said three times is added at once. You can remove it in the Directory.",
                    isOn: Binding(get: { settings.learnsFromOthers(store) }, set: { settings[.learnsFromOthers] = $0 ? .yes : .no })
                )
            }
            if settings.isOn(.projectWords) { ProjectFolders(projects: model.personal.projects) }
        }
    }
}

/// Where the projects are.
private struct ProjectFolders: View {
    @ObservedObject var projects: ProjectContext
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if !projects.repos.isEmpty { Text("\(projects.repos.count) found").foregroundStyle(.secondary) }
                Button("Add Folder\u{2026}", action: add)
            }
        } label: {
            Text("Project folders")
            Text("So project names are spelled right in coding apps.")
        }
        .settingsRow("projects")
        ForEach(settings.projectFolders, id: \.path) { folder in
            LabeledContent((folder.path as NSString).abbreviatingWithTildeInPath) {
                if folder != settings.projectsFolder {
                    Button("Remove") {
                        settings[.moreProjectFolders].removeAll { $0 == folder.path }
                        projects.refresh(force: true)
                    }
                    .accessibilityLabel("Remove \(folder.lastPathComponent)")
                }
            }
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url, !settings.projectFolders.contains(url) else { return }
        settings[.moreProjectFolders].append(url.path)
        projects.refresh(force: true)
    }
}
