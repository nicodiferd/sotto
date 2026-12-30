import Charts
import SwiftUI

/// Home as it is with the switch on, or as 3.0 had it.
struct HomeView: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        if !settings.isOn(.newHome) {
            HomeClassic()
        } else if settings.isOn(.quietHome) {
            HomeQuiet()
        } else {
            HomeNow()
        }
    }
}

/// Home as in 3.0.
struct HomeClassic: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus
    @EnvironmentObject private var permissions: Permissions
    @EnvironmentObject private var backups: BackupService
    @EnvironmentObject private var navigation: DashboardNavigation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
                header
                if store.unreadableCount > 0 { unreadableWarning }
                if store.copyProblem != nil { copyWarning }
                if AppModel.shared.backups.hasNoCopyFromBefore4, !settings[.knowsOfNoCopy] {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Store.neverCopied).foregroundStyle(Theme.quiet)
                        Spacer(minLength: 8)
                        Button("OK") { settings[.knowsOfNoCopy] = true }
                    }
                }
                setup
                stats
                activity
                safety
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Home")
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            LogoTile(size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text("Sotto").font(.largeTitle.weight(.semibold))
                Text("Say it quietly. Keep it all.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Hotkeys.dictateDescription)
                    .font(.title3.weight(.medium).monospaced())
                Text("Hold to talk, or tap twice")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var copyWarning: some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                Label(
                    Store.noCopy,
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(Theme.warning)
                Spacer(minLength: 8)
                Button("Try Again") { store.finishUpgrade() }
            }
        }
    }

    private var unreadableWarning: some View {
        Card {
            Label(
                "\(store.unreadableCount) dictations cannot be read with the current key. Import the recovery key they were made with in Settings.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(Theme.warning)
        }
    }

    // MARK: Setup

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Setup")
            Card { SetupList() }
        }
    }

    // MARK: Stats

    private var stats: some View {
        let stats = store.stats
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Your dictation")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                StatTile(value: stats.words.formatted(), label: "Words dictated", symbol: "text.word.spacing")
                StatTile(value: stats.dictations.formatted(), label: "Dictations", symbol: "waveform")
                StatTile(value: formatDuration(stats.speakingSeconds), label: "Time speaking", symbol: "timer")
                StatTile(
                    value: formatDuration(stats.minutesSaved * 60), label: "Saved vs typing", symbol: "hare")
            }
        }
    }

    private var activity: some View {
        let days = store.dailyWords()
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Last 14 days")
            Card {
                if days.allSatisfy({ $0.words == 0 }) {
                    Text("Words per day will appear here after your first dictation.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    Chart(days, id: \.day) { entry in
                        BarMark(
                            x: .value("Day", entry.day, unit: .day),
                            y: .value("Words", entry.words)
                        )
                        .foregroundStyle(Theme.accent)
                        .cornerRadius(3)
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                        }
                    }
                    .frame(height: 140)
                    .accessibilityLabel("Words dictated per day over the last 14 days")
                }
            }
        }
    }

    // MARK: Safety

    private var safety: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Safety net")
            Card {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "lock.shield")
                        .font(.title2)
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("History is encrypted and backed up on this Mac")
                            .font(.body.weight(.medium))
                        Text(backupSummary)
                            .foregroundStyle(.secondary)
                        if let error = backups.lastError {
                            Text("Last backup failed: \(error)").foregroundStyle(Theme.warning)
                        }
                    }
                    Spacer()
                    Button("Back Up Now") { backups.backupNow() }
                        .disabled(store.items.isEmpty)
                }
            }
        }
    }

    private var backupSummary: String {
        guard settings.backupsEnabled else { return "Automatic backups are turned off in Settings." }
        guard let last = backups.lastBackup else { return "The first backup is made after your first dictation." }
        return "\(backups.snapshots.count) snapshots kept. Last backup \(last.relativeDescription)."
    }
}

/// What dictating needs: the microphone, pasting and the two models. With
/// `onlyProblems`, only the rows that still want something from the owner.
struct SetupList: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus
    @EnvironmentObject private var permissions: Permissions
    @EnvironmentObject private var navigation: DashboardNavigation
    var onlyProblems = false

    enum Part: CaseIterable { case microphone, paste, speech, cleanup }

    /// The parts that are not ready, in the order they are shown.
    @MainActor
    static func problems(settings: AppSettings, models: ModelStatus, permissions: Permissions) -> [Part] {
        var parts: [Part] = []
        if permissions.microphone != .authorized { parts.append(.microphone) }
        if settings.autoPaste, !permissions.accessibility { parts.append(.paste) }
        if models.speech != .ready { parts.append(.speech) }
        if settings.cleanupEnabled, models.polish != .ready { parts.append(.cleanup) }
        return parts
    }

    var body: some View {
        let shown = onlyProblems ? SetupList.problems(settings: settings, models: models, permissions: permissions) : Part.allCases
        VStack(spacing: 12) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, part in
                if index > 0 { Divider() }
                switch part {
                case .microphone: microphoneRow
                case .paste: accessibilityRow
                case .speech:
                    modelRow(
                        title: "Speech model",
                        detail: "\(models.speechName), about 0.6 GB, runs on this Mac", state: models.speech,
                        actionTitle: "Retry", isOff: false
                    ) {
                        Task { await model.loadSpeechModel() }
                    }
                case .cleanup:
                    modelRow(
                        title: "Cleanup model", detail: polishDetail, state: settings.cleanupEnabled ? models.polish : .notDownloaded,
                        actionTitle: settings.cleanupEnabled ? "Download" : "Turn On", isOff: !settings.cleanupEnabled
                    ) {
                        if settings.cleanupEnabled {
                            Task { await model.loadPolishModel() }
                        } else {
                            navigation.open("settings:cleanup")
                        }
                    }
                }
            }
        }
    }

    private var polishDetail: String {
        guard settings.cleanupEnabled else { return "Cleanup is off. No model touches your words." }
        let title = AppSettings.polishModels.first { $0.id == settings.polishModelID }?.title ?? settings.polishModelID
        return "\(title). Fixes grammar and punctuation on this Mac."
    }

    private var microphoneRow: some View {
        let granted = permissions.microphone == .authorized
        return SetupRow(
            title: "Microphone",
            detail: granted ? "Sotto only listens while you dictate." : "Needed to hear you. Audio never leaves this Mac.",
            status: granted ? .ok : .action
        ) {
            if !granted {
                Button(permissions.microphone == .notDetermined ? "Allow" : "Open Settings") {
                    if permissions.microphone == .notDetermined {
                        Task { _ = await permissions.requestMicrophone() }
                    } else {
                        OutputService.openMicrophoneSettings()
                    }
                }
            }
        }
    }

    private var accessibilityRow: some View {
        let granted = permissions.accessibility
        let wanted = settings.autoPaste
        return SetupRow(
            title: "Paste at the cursor",
            detail: !wanted
                ? "Pasting is off. Text is copied to the clipboard only."
                : granted
                    ? "Finished text is pasted into the app you are using."
                    : "Needs Accessibility access. Without it, text is only copied.",
            status: !wanted ? .off : granted ? .ok : .action
        ) {
            if wanted && !granted {
                Button("Allow") { OutputService.requestAccessibility() }
            }
        }
    }

    private func modelRow(
        title: String, detail: String, state: ModelState, actionTitle: String, isOff: Bool, action: @escaping () -> Void
    ) -> some View {
        var status: SetupRow<AnyView>.Status = .action
        var text = detail
        var progress: Double?
        var showButton = false
        switch state {
        case .ready: status = .ok
        case .notDownloaded:
            status = isOff ? .off : .action
            showButton = true
        case .downloading(let fraction):
            status = .working
            progress = fraction
            text = "Downloading from Hugging Face, \(Int(fraction * 100))%"
        case .loading:
            status = .working
            text = "Loading into memory"
        case .failed(let message):
            status = .action
            text = message
            showButton = true
        }
        return SetupRow(title: title, detail: text, status: status) {
            AnyView(
                Group {
                    if let progress {
                        ProgressView(value: progress).frame(width: 120)
                    } else if showButton {
                        Button(actionTitle, action: action)
                    }
                })
        }
    }
}

struct SetupRow<Trailing: View>: View {
    enum Status { case ok, action, working, off }

    let title: String
    let detail: String
    let status: Status
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var icon: some View {
        switch status {
        case .ok:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                .accessibilityLabel("Ready")
        case .action:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.warning)
                .accessibilityLabel("Needs attention")
        case .working:
            ProgressView().controlSize(.small)
        case .off:
            Image(systemName: "minus.circle").foregroundStyle(.secondary)
                .accessibilityLabel("Off")
        }
    }
}

struct StatTile: View {
    let value: String
    let label: String
    let symbol: String

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text(value)
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(label)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
