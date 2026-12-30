import SwiftUI

/// The sounds of a dictation: which ones, whether it begins with one, how loud.
struct SoundsSection: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var trials: Trials

    /// Off, or one of the two sets, as one choice.
    private var choice: Binding<PillSoundSet> {
        Binding(
            get: { settings.soundsOn ? settings[.soundSet] : .none },
            set: { set in
                if settings.playSounds != (set != .none) { settings.playSounds = set != .none }
                if set != .none, settings[.soundSet] != set { settings[.soundSet] = set }
            })
    }

    private var isOn: Bool { settings.soundsOn }

    /// While a test decides about the start sound, or has just ended because the owner chose.
    private var notice: String? {
        trials.deciding(.startSound) ?? (trials.said?.contains(Trial.startSound.title) == true ? trials.said : nil)
    }

    var body: some View {
        Section {
            if settings.isOn(.pillSounds) {
                Picker("Sounds", selection: choice) {
                    Text("Off").tag(PillSoundSet.none)
                    Text(PillSoundSet.classic.title).tag(PillSoundSet.classic)
                    Text(PillSoundSet.soft.title).tag(PillSoundSet.soft)
                }
                .settingsRow("sounds")
            } else {
                Toggle("Sounds", isOn: $settings.playSounds).settingsRow("sounds")
            }
            if isOn {
                Toggle(isOn: settings.binding(.startSound)) {
                    Text("Start sound")
                    if let notice { Text(notice) }
                }
                if settings.isOn(.pillSounds) {
                    LabeledContent("Volume") {
                        HStack(spacing: 8) {
                            Slider(value: settings.binding(.soundVolume), in: 0.1...1)
                                .frame(width: 120)
                                .accessibilityLabel("Volume of the sounds")
                            Menu("Play") {
                                ForEach(PillSound.allCases, id: \.self) { sound in
                                    Button(sound.rawValue.capitalized) { PillSounds.audition(sound, settings) }
                                }
                            }
                            .fixedSize()
                            .help("Hear one of the sounds")
                        }
                    }
                }
            }
        }
    }
}

/// Music that is playing is paused for a dictation.
struct MediaSection: View {
    @EnvironmentObject private var controller: DictationController
    @EnvironmentObject private var settings: AppSettings
    @State private var mediaPermission: [String: MediaPauser.Permission] = [:]

    var body: some View {
        Section {
            SwitchRow(
                "Pause Spotify and Music while I dictate",
                help: "Only a player that is playing is paused, and it resumes when you stop. macOS asks once to let Sotto control each player: open Spotify or Music, then click Check to answer that now instead of during a dictation.",
                isOn: $settings.pauseMediaWhileDictating
            )
            .settingsRow("media")
            .onChange(of: settings.pauseMediaWhileDictating) { _, enabled in
                if enabled { checkMediaPermission() }
            }
            if settings.pauseMediaWhileDictating {
                LabeledContent("Permission") {
                    HStack(spacing: 8) {
                        Text(mediaPermissionSummary).foregroundStyle(.secondary)
                        Button("Check") { checkMediaPermission() }
                        if mediaPermission.values.contains(.denied) {
                            Button("Open Settings") { OutputService.openAutomationSettings() }
                        }
                    }
                }
            }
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
}
