import SwiftUI

/// Which microphone records: one that is chosen, or the first connected of
/// a list in the owner's order. And a check that tells which one hears best.
struct MicrophoneOrderSection: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var model: AppModel
    @State private var now = Microphones.Connected(inputs: [])
    @State private var microphones: [AudioDevices.Input] = []
    @State private var isChecking = false

    private var connected: [AudioDevices.Input] { now.inputs }
    private var list: [Microphones.Ranked] { Microphones.listed(settings, now) }

    var body: some View {
        Section {
            // Only the one in force is shown.
            if !settings.isOn(.pillMicOrder) {
                Picker(selection: $settings.microphoneUID) {
                    Text("System default").tag("")
                    ForEach(microphones) { Text($0.name).tag($0.uid) }
                    if !settings.microphoneUID.isEmpty, !microphones.contains(where: { $0.uid == settings.microphoneUID }) {
                        Text("Not connected").tag(settings.microphoneUID)
                    }
                } label: {
                    Text("Microphone")
                    Text(SettingsHelp.microphone)
                }
                .settingsRow("microphone")
            }
            Toggle(isOn: settings.binding(for: .pillMicOrder)) {
                Text("Use my microphones in this order")
                Text(SettingsHelp.micOrder)
            }
            .settingsRow("micOrder")
            if settings.isOn(.pillMicOrder) {
                ForEach(Array(list.enumerated()), id: \.element.uid) { index, microphone in
                    let isThere = connected.contains { $0.uid == microphone.uid }
                    HStack(spacing: 8) {
                        Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                        Text(microphone.name).lineLimit(1).truncationMode(.middle)
                        if !isThere { Text("not connected").foregroundStyle(.secondary).lineLimit(1).fixedSize() }
                        Spacer(minLength: 12)
                        Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(index == 0)
                            .accessibilityLabel("Move \(microphone.name) up")
                        Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(index == list.count - 1)
                            .accessibilityLabel("Move \(microphone.name) down")
                        if !isThere {
                            Button { remove(microphone) } label: { Image(systemName: "minus.circle") }
                                .accessibilityLabel("Remove \(microphone.name) from the list")
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
            LabeledContent("Microphone check") {
                Button("Check\u{2026}") { isChecking = true }
                    .disabled(model.models.speech != .ready)
                    .accessibilityLabel("Check the microphones")
            }
        }
        .onAppear {
            now = .now
            microphones = AudioDevices.inputs()
        }
        .sheet(isPresented: $isChecking) {
            MicCheckSheet(check: MicCheck(), inputs: connected) { best in
                guard let best else { return }
                Microphones.use(uid: best.uid, name: best.name, settings, now)
            }
        }
    }

    private func move(_ index: Int, by step: Int) {
        var order = list
        guard order.indices.contains(index), order.indices.contains(index + step) else { return }
        order.swapAt(index, index + step)
        settings[.micOrder] = order
    }

    private func remove(_ microphone: Microphones.Ranked) {
        settings[.micOrder] = list.filter { $0.uid != microphone.uid }
    }
}

/// Reads two sentences with each microphone and compares how they were heard.
@MainActor
final class MicCheck: ObservableObject {
    struct Result: Identifiable, Equatable {
        let uid: String
        let name: String
        /// Share of the words that came out right, 0...1.
        var accuracy: Double
        /// How far the voice stands above the room, in decibels.
        var clarity: Double
        var id: String { uid }
        /// Words first. Clarity only decides between microphones that heard the same.
        var score: Double { accuracy * 100 + min(max(clarity, 0), 40) / 8 }
    }

    enum Phase: Equatable {
        case waiting
        case listening(String, Int)
        case working(String)
        case done
        case problem(String)
    }

    static let sentences = [
        "The ferry leaves the harbor at seven every morning.",
        "Please send the notes to the whole team before Friday.",
    ]
    static let seconds = 8

    /// A microphone is open for a check. No dictation starts meanwhile.
    private(set) static var isRunning = false

    @Published private(set) var phase = Phase.waiting
    @Published private(set) var results: [Result] = []
    private var task: Task<Void, Never>?

    init() {}

    /// A finished check, to show how it looks.
    init(results: [Result]) {
        self.results = results
        phase = .done
    }

    /// Nil when none of them heard a word: then there is nothing to choose.
    var best: Result? { results.filter { $0.accuracy > 0 }.max { $0.score < $1.score } }

    func run(_ inputs: [AudioDevices.Input], transcriber: Transcriber, isRecording: Bool) {
        guard !isRecording else {
            phase = .problem("Finish the recording that is running first.")
            return
        }
        guard !Self.isRunning else { return }
        results = []
        Self.isRunning = true
        task = Task {
            defer { Self.isRunning = false }
            for input in inputs {
                guard !Task.isCancelled else { return }
                let recorder = AudioRecorder()
                guard (try? recorder.start(writer: nil, microphone: input.uid)) != nil else { continue }
                // Unplugged since: what records now is another one.
                guard recorder.usedChosenMicrophone else {
                    recorder.stop()
                    continue
                }
                for left in stride(from: Self.seconds, to: 0, by: -1) {
                    phase = .listening(input.name, left)
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { break }
                }
                let samples = recorder.stop()
                guard !Task.isCancelled else { return }
                phase = .working(input.name)
                let heard = (try? await transcriber.transcribe(samples)) ?? ""
                results.append(Self.judge(uid: input.uid, name: input.name, samples: samples, heard: heard))
            }
            phase = .done
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// How well a microphone did, from its sound and what the speech model made of it.
    static func judge(uid: String, name: String, samples: [Float], heard: String) -> Result {
        Result(uid: uid, name: name, accuracy: accuracy(of: heard), clarity: clarity(of: samples))
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// One minus the share of words that are wrong, missing or extra.
    static func accuracy(of heard: String) -> Double {
        let wanted = words(sentences.joined(separator: " "))
        let got = words(heard)
        guard !got.isEmpty else { return 0 }
        var row = Array(0...got.count)
        for (i, word) in wanted.enumerated() {
            var previous = row[0]
            row[0] = i + 1
            for (j, other) in got.enumerated() {
                let next = min(row[j] + 1, row[j + 1] + 1, previous + (word == other ? 0 : 1))
                previous = row[j + 1]
                row[j + 1] = next
            }
        }
        return max(0, 1 - Double(row[got.count]) / Double(wanted.count))
    }

    /// The loud tenth against the quiet tenth of 20 ms stretches, in decibels.
    static func clarity(of samples: [Float]) -> Double {
        let frame = AudioJournal.sampleRate / 50
        var levels: [Double] = []
        var index = 0
        while index + frame <= samples.count {
            var sum: Float = 0
            for sample in samples[index..<index + frame] { sum += sample * sample }
            levels.append(20 * log10(max(Double((sum / Float(frame)).squareRoot()), 0.000_01)))
            index += frame
        }
        guard levels.count >= 20 else { return 0 }
        levels.sort()
        return levels[levels.count * 9 / 10] - levels[levels.count / 10]
    }
}

struct MicCheckSheet: View {
    @StateObject var check: MicCheck
    let inputs: [AudioDevices.Input]
    /// Called with the best one when the owner wants it first.
    var use: (MicCheck.Result?) -> Void = { _ in }
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Microphone check").font(.title2.weight(.semibold))
            switch check.phase {
            case .waiting:
                Text("Read these two sentences aloud, once per microphone. Nothing is saved.")
                    .foregroundStyle(Theme.quiet)
                sentences
            case .listening(let name, let left):
                Label("\(name): read now, \(left) s", systemImage: "mic.fill").font(.headline)
                sentences
            case .working(let name):
                HStack { ProgressView().controlSize(.small); Text("Listening to \(name)") }
            case .done:
                if check.results.isEmpty {
                    Text("No microphone could be opened.").foregroundStyle(Theme.quiet)
                } else if check.best == nil {
                    Text("No microphone heard the sentences.").foregroundStyle(Theme.quiet)
                }
            case .problem(let text):
                Text(text).foregroundStyle(Theme.quiet)
            }
            if !check.results.isEmpty { table }
            HStack {
                Spacer()
                Button(isOver ? "Close" : "Cancel") {
                    check.stop()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                if check.phase == .waiting {
                    Button("Start") {
                        check.run(
                            inputs, transcriber: model.transcriber,
                            isRecording: model.controller.isRecording || model.meetings.isRecording)
                    }
                        .keyboardShortcut(.defaultAction)
                        .disabled(inputs.isEmpty || Practice.isOn)
                } else if check.phase == .done, let best = check.best {
                    Button(model.settings.isOn(.pillMicOrder) ? "Put \(best.name) First" : "Use \(best.name)") {
                        use(best)
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .onDisappear { check.stop() }
    }

    private var isOver: Bool {
        if case .problem = check.phase { return true }
        return check.phase == .done
    }

    private var sentences: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(MicCheck.sentences, id: \.self) { Text($0).font(.title2) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var table: some View {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
            GridRow {
                Text("Microphone")
                Text("Words right")
                Text("Voice over noise")
            }
            .font(.caption)
            .foregroundStyle(Theme.quiet)
            ForEach(check.results) { result in
                GridRow {
                    HStack(spacing: 8) {
                        Text(result.name).lineLimit(1)
                        if check.phase == .done, result.id == check.best?.id {
                            Text("Best").font(.caption.weight(.semibold)).foregroundStyle(Theme.quiet)
                        }
                    }
                    Text("\(Int((result.accuracy * 100).rounded()))%").monospacedDigit()
                    Text("\(Int(result.clarity.rounded())) dB").monospacedDigit()
                }
            }
        }
    }
}
