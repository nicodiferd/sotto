import SwiftUI

/// How the pill looks, where it sits, and what it does while you dictate.
struct PillSection: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var trials: Trials
    @State private var preview = PillPreview.State.recording
    @State private var playing: Task<Void, Never>?

    /// While a test decides about the words, or has just ended because the owner chose.
    private var liveWordsNotice: String? {
        trials.deciding(.liveWords) ?? (trials.said?.contains(Trial.liveWords.title) == true ? trials.said : nil)
    }

    var body: some View {
        Section {
            VStack(spacing: 8) {
                PillView(face: preview.face, look: settings[.pillLook], size: settings[.pillSize])
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel("Preview of the pill: \(preview.face.spoken)")
                Button(playing == nil ? "Play" : "Stop") { play() }
                    .accessibilityLabel(playing == nil ? "Play a dictation in the preview" : "Stop the preview")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            Picker("Look", selection: settings.binding(.pillLook)) {
                ForEach(PillLook.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Size", selection: settings.binding(.pillSize)) {
                ForEach(PillSize.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Place", selection: settings.binding(.pillPlace)) {
                ForEach(PillPlace.allCases) { Text($0.title).tag($0) }
            }
            if !settings[.pillSpots].isEmpty {
                LabeledContent("You dragged it") {
                    Button("Put It Back") { settings[.pillSpots] = [:] }
                }
            }
            if settings.isOn(.pillSettles) {
                Picker("Appears", selection: settings.binding(.pillDelay)) {
                    Text("At once").tag(0)
                    Text("After 0.15 s").tag(150)
                    Text("After 0.3 s").tag(300)
                }
            }
            if !Practice.isOn, settings.isOn(.pillControls) {
                ShortcutRow(.fixLast)
            }
        }
        .onDisappear { playing?.cancel() }
        Section {
            Toggle(isOn: settings.binding(for: .pillLiveWords)) {
                Text(Feature.pillLiveWords.title)
                Text(liveWordsNotice ?? "Your last two lines, above the pill.")
            }
            Toggle(isOn: settings.binding(for: .quickNote)) {
                Text(Feature.quickNote.title)
                Text("Tap the shortcut to open a note. Hold it to dictate one.")
            }
            if !Practice.isOn, settings.isOn(.quickNote) {
                ShortcutRow(.quickNote)
            }
            Toggle(isOn: settings.binding(for: .editByVoice)) {
                Text(Feature.editByVoice.title)
                Text("Select text and say what to do: \u{201C}shorter\u{201D}, \u{201C}make it a list\u{201D}. Anything else replaces the selection.")
            }
            if settings.isOn(.editByVoice) {
                Toggle("Preview edits first", isOn: settings.binding(.editPreview))
                if !Practice.isOn { ShortcutRow(.draft) }
            }
        } header: {
            Text("While you dictate")
        } footer: {
            Text("Point at the pill for its buttons. Drag it to move it.")
        }
    }

    /// A made-up dictation, in the preview only. Nothing is recorded.
    private func play() {
        if let playing {
            playing.cancel()
            self.playing = nil
            return
        }
        playing = Task {
            for (state, seconds) in PillPreview.story {
                guard !Task.isCancelled else { break }
                preview = state
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
            playing = nil
        }
    }
}

/// Stand-ins for the preview in Settings.
enum PillPreview {
    enum State: String {
        case arming, recording, cleaning, pasted

        @MainActor var face: PillFace {
            switch self {
            case .arming: return PillFace(state: .arming, levels: PillShots.levels(0))
            case .recording: return PillFace(state: .recording, levels: PillShots.levels(0.8), started: Date().addingTimeInterval(-7))
            case .cleaning: return PillFace(state: .cleaning, note: PillWords.escAsHeard)
            case .pasted: return PillFace(state: .ended(PillWords.pasted))
            }
        }
    }

    static let story: [(State, Double)] = [
        (.arming, 0.4), (.recording, 2.2), (.cleaning, 1.2), (.pasted, 1.3), (.recording, 0.1),
    ]
}
