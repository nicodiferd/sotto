import SwiftUI

/// The cleanup style and the models.
struct CleanupSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus

    var body: some View {
        Section {
            Picker(selection: cleanupChoice) {
                Text("Off").tag("off")
                ForEach(AppSettings.CleanupStyle.allCases) { Text($0.title).tag($0.rawValue) }
            } label: {
                RowLabel("Cleanup", help: "Both models run on this Mac. They are downloaded once from Hugging Face, and nothing you say is sent anywhere. What was heard is always kept next to the cleaned text.")
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Cleanup")
            .settingsRow("cleanup")
            Text(settings.cleanupEnabled ? settings.cleanupStyle.summary : "Your words stay as heard. Symbols, line breaks and Directory spellings still apply.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if settings.cleanupEnabled {
                Picker("Cleanup model", selection: $settings.polishModelID) {
                    ForEach(AppSettings.polishModels) { Text($0.title).tag($0.id) }
                }
                .settingsRow("model")
                .onChange(of: settings.polishModelID) { _, id in
                    Task {
                        await model.unloadPolishModel()
                        if settings.isPolishModelDownloaded(id) { await model.loadPolishModel() }
                    }
                }
                .disabled(models.polish.isBusy)
                waiting
            }
            LabeledContent("Speech model") {
                HStack(spacing: 8) {
                    if models.speech == .ready, case .downloading(let fraction) = models.nextSpeech {
                        Text("Better model on its way").foregroundStyle(.secondary)
                        ProgressView(value: fraction).frame(width: 80)
                    }
                    if models.speech == .ready, case .failed(let error) = models.nextSpeech {
                        WarningLabel("The better model could not be loaded").help(error)
                        Button("Try Again") { Task { await model.changeSpeechModel() } }
                    }
                    status(models.speech, ready: "\(models.speechName) ready") { await model.loadSpeechModel() }
                }
            }
            .settingsRow("speech")
        }
    }

    /// What the cleanup model is waiting for. Nothing once it is ready.
    @ViewBuilder private var waiting: some View {
        switch models.polish {
        case .ready:
            EmptyView()
        case .notDownloaded:
            LabeledContent("Not downloaded yet") { Button("Download") { Task { await model.loadPolishModel() } } }
        case .downloading(let fraction):
            LabeledContent("Downloading") { ProgressView(value: fraction).frame(width: 140) }
        case .loading:
            Text("Loading").foregroundStyle(.secondary)
        case .failed(let error):
            HStack(alignment: .firstTextBaseline) {
                WarningLabel(error)
                Spacer(minLength: 12)
                Button("Try Again") { Task { await model.loadPolishModel() } }
            }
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

    @ViewBuilder private func status(_ state: ModelState, ready: String, load: @escaping () async -> Void) -> some View {
        switch state {
        case .ready:
            Label {
                Text(ready)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            }
        case .notDownloaded: Button("Download") { Task { await load() } }
        case .downloading(let fraction): ProgressView(value: fraction).frame(width: 140)
        case .loading: Text("Loading").foregroundStyle(.secondary)
        case .failed(let error):
            HStack(spacing: 8) {
                WarningLabel(error)
                Button("Try Again") { Task { await load() } }
            }
        }
    }
}
