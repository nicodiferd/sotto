import SwiftUI

/// Teaches Sotto the user's voice right away: read a few sentences aloud.
/// The recording stays in memory and is thrown away; only the numbers that
/// describe the voice are kept.
struct ReadAloudSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var reading = VoiceReading()

    static let text = """
        This morning I walked to the market before the rain started. I bought bread, two kinds of apples \
        and a small jar of honey, then talked with the baker about the weather. She thinks the week will \
        stay cold, but I am not so sure. On the way back I stopped by the river, watched the boats for a \
        while, and wrote down what I still want to do before Friday.
        """

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Teach Sotto your voice").font(.title2.weight(.semibold))
                Text("Read this aloud the way you normally talk. The recording is not saved, only numbers that describe your voice, encrypted on this Mac.")
                    .foregroundStyle(Theme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(Self.text)
                .font(.title2)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            status
            HStack {
                Spacer()
                Button(reading.phase == .done ? "Done" : "Cancel") { dismiss() }
                    .keyboardShortcut(reading.phase == .done ? .defaultAction : .cancelAction)
                switch reading.phase {
                case .done: EmptyView()
                case .recording:
                    Button("Finish") { reading.finish(model) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(reading.seconds < VoiceReading.least)
                default:
                    Button("Start Reading") { reading.start(model) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(reading.phase == .listening)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .onDisappear { reading.cancel() }
    }

    @ViewBuilder private var status: some View {
        switch reading.phase {
        case .ready:
            Text("About 20 seconds. Best in a quiet room, with the microphone you use for calls.")
                .foregroundStyle(Theme.quiet)
        case .recording:
            HStack(spacing: 8) {
                Image(systemName: "mic.fill").foregroundStyle(Theme.recording).accessibilityHidden(true)
                ProgressView(value: min(1, reading.seconds / VoiceReading.enough))
                Text("\(Int(reading.seconds)) sec").monospacedDigit().foregroundStyle(Theme.quiet)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recording, \(Int(reading.seconds)) seconds")
        case .listening:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Listening to your voice").foregroundStyle(Theme.quiet)
            }
        case .done:
            Label {
                Text("Sotto knows your voice now.")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            }
        case .problem(let text):
            WarningLabel(text)
        }
    }
}

/// Records the reading in memory and learns from it.
@MainActor
final class VoiceReading: ObservableObject {
    enum Phase: Equatable {
        case ready, recording, listening, done
        case problem(String)
    }

    static let least = 8.0
    static let enough = 20.0

    @Published private(set) var phase = Phase.ready
    @Published private(set) var seconds = 0.0
    private var recorder: AudioRecorder?
    private var clock: Timer?
    private var closed = false

    func start(_ model: AppModel) {
        guard !model.controller.isRecording, !model.meetings.isRecording else {
            phase = .problem("Finish the recording that is running first.")
            return
        }
        closed = false
        // The practice copy only runs the clock.
        guard !Practice.isOn else { return run(model) }
        Task { [weak self, weak model] in
            guard let self, let model else { return }
            guard await model.permissions.requestMicrophone() else {
                phase = .problem("Microphone access is off in System Settings.")
                return
            }
            // The sheet may be gone by the time macOS has its answer.
            guard !closed, phase != .recording else { return }
            let recorder = AudioRecorder()
            do {
                try recorder.start(writer: nil, microphone: Microphones.wanted(model.settings))
            } catch {
                phase = .problem(error.localizedDescription)
                return
            }
            self.recorder = recorder
            run(model)
        }
    }

    private func run(_ model: AppModel) {
        seconds = 0
        phase = .recording
        let started = Date()
        clock = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self, weak model] _ in
            Task { @MainActor in
                guard let self, let model, self.phase == .recording else { return }
                self.seconds = Date().timeIntervalSince(started)
                // Nobody needs a minute for this; the microphone does not stay open.
                if self.seconds > 60 || OnlyOne.isAside { self.finish(model) }
            }
        }
    }

    func finish(_ model: AppModel) {
        guard phase == .recording else { return }
        let samples = recorder?.stop() ?? []
        self.recorder = nil
        clock?.invalidate()
        phase = .listening
        Task { await learn(samples, model) }
    }

    func learn(_ samples: [Float], _ model: AppModel) async {
        let voices = model.voices
        let forgets = model.store.forgets
        do {
            let found: VoiceSample?
            if Practice.isOn {
                try await Task.sleep(nanoseconds: 1_500_000_000)
                found = PracticeMeeting.ownVoice(seconds)
            } else {
                found = try await Task.detached(priority: .userInitiated) { try await voices.soloPrint(samples) }.value
            }
            guard !closed else { return }
            guard var sample = found, sample.seconds >= OwnerVoice.confirmedSeconds else {
                phase = .problem("That was too short, or more than one voice was heard. Try again somewhere quiet.")
                return
            }
            // Closed while Sotto was listening: the user changed their mind.
            guard !closed else { return }
            guard model.store.forgets == forgets else { return phase = .ready }
            sample.confirmed = true
            var owner = model.store.ownerVoice
            owner.add(sample)
            model.store.saveOwnerVoice(owner)
            phase = .done
        } catch {
            phase = .problem("The voice models could not be loaded. Check your connection and try again.")
        }
    }

    func cancel() {
        closed = true
        clock?.invalidate()
        _ = recorder?.stop()
        recorder = nil
        if phase == .recording { phase = .ready }
    }

    /// For the screenshots.
    func show(_ phase: Phase, seconds: Double) {
        self.phase = phase
        self.seconds = seconds
    }
}
