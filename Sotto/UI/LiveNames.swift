import SwiftUI

extension MeetingController {
    /// A meeting as the screen should show it: with live names while it runs
    /// and until the pass after it is done, as saved otherwise.
    func shown(_ meeting: Meeting) -> (meeting: Meeting, segments: [MeetingSegment], live: LiveNamer.View?) {
        guard liveID == meeting.id, let view = liveView else { return (meeting, meeting.marked(store.segments(of: meeting.id)), nil) }
        var shown = meeting
        shown.details.speakerNames = view.names
        shown.details.recognized = view.names.keys.filter { !view.given.contains($0) && view.names[$0] != meeting.onlyTypedPerson }
        shown.details.suggestions = view.suggestions.mapValues { NameSuggestion(name: $0, reason: .voice) }
        shown.details.meByVoice = store.ownerVoice.profile != nil ? true : nil
        // A line may have been transcribed after the last look at the voices.
        // A cut line keeps its id on its first piece, so nothing shows twice.
        let known = Set(view.segments.map(\.id))
        let latest = store.segments(of: meeting.id).filter { !known.contains($0.id) }.map { line in
            var line = line
            line.speaker = LiveNamer.pending
            return line
        }
        return (shown, latest.isEmpty ? view.segments : (view.segments + latest).sorted { $0.start < $1.start }, view)
    }
}

extension MeetingController {
    /// The saved lines, uncut, each under the voice that starts it.
    func wholeLines(_ meeting: Meeting, _ shown: [MeetingSegment]) -> [MeetingSegment] {
        guard liveID == meeting.id else { return shown }
        let speakers = Dictionary(shown.map { ($0.id, $0.speaker) }, uniquingKeysWith: { first, _ in first })
        return store.segments(of: meeting.id).map { line in
            var line = line
            line.speaker = speakers[line.id] ?? LiveNamer.pending
            return line
        }
    }
}

/// The name above a line while the meeting runs. Click it to say who this
/// is: the name goes to everything that voice said and will say.
struct LiveSpeakerLabel: View {
    let meeting: Meeting
    let turn: Meeting.Turn
    /// Nil once the call is over and its names are being gone over.
    let name: ((Meeting.Turn) -> Void)?

    private var speaker: String { turn.speaker }
    private var isMe: Bool { speaker == MeetingSegment.me }
    private var shown: String { meeting.name(for: speaker) }

    var body: some View {
        if speaker == LiveNamer.pending {
            Text("\u{2026}")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityLabel("Speaker not known yet")
        } else {
            HStack(spacing: 6) {
                let label = Text(shown)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isMe ? Theme.accent : isNamed ? Color.primary : Color.secondary)
                if let name {
                    Button { name(turn) } label: { label }
                        .buttonStyle(.plain)
                        .help(isNamed ? "Change who this is" : "Say who this is")
                        .accessibilityLabel("Said by \(shown). \(isNamed ? "Change" : "Say") who this is")
                } else {
                    label
                }
                mark
            }
        }
    }

    private var isNamed: Bool {
        switch meeting.nameSource(for: speaker) {
        case .given, .recognized: return true
        default: return false
        }
    }

    @ViewBuilder private var mark: some View {
        switch meeting.nameSource(for: speaker) {
        case .recognized where !isMe:
            Image(systemName: "waveform")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .help("Recognized by voice")
                .accessibilityLabel("Recognized by voice")
        case .suggested(let suggestion):
            Text("maybe \(suggestion.name)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .help(suggestion.explanation)
        default:
            EmptyView()
        }
    }
}

/// The voice being named. It holds on to the voice itself: the line that was
/// clicked can still turn out to be somebody else's while the user types.
struct LiveNaming: Identifiable {
    let id = UUID()
    let voices: [LiveNamer.Voice]
    /// The voice of the line that was clicked.
    let clicked: LiveNamer.Voice?
    let isMe: Bool
    let title: String
    let current: String
    /// The guess first, then people expected here that no voice has yet.
    let likely: [String]
    /// The words that were clicked.
    let sample: String

    @MainActor
    init?(_ turn: Meeting.Turn, in shown: (meeting: Meeting, segments: [MeetingSegment], live: LiveNamer.View?), usual: [String]) {
        let speaker = turn.speaker
        guard let voices = shown.live?.voices[speaker], !voices.isEmpty else { return nil }
        self.voices = voices
        clicked = turn.segments.compactMap { shown.live?.lineVoices[$0] }.first
        isMe = speaker == MeetingSegment.me
        title = shown.meeting.name(for: speaker)
        current = shown.meeting.details.speakerNames[speaker] ?? ""
        let taken = Set(shown.meeting.details.speakerNames.values.map(VocabularyText.key))
        var names = shown.meeting.details.suggestions?[speaker].map { [$0.name] } ?? []
        for person in shown.meeting.details.people + usual
        where !taken.contains(VocabularyText.key(person)) && !names.contains(where: { VocabularyText.key($0) == VocabularyText.key(person) }) {
            names.append(person)
        }
        likely = Array(names.prefix(6))
        sample = turn.text
    }
}

/// Who is this voice? One click for people who are expected, or type a name.
struct LiveNameForm: View {
    @EnvironmentObject private var meetings: MeetingController
    @Environment(\.dismiss) private var dismiss
    let naming: LiveNaming
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Who is \(naming.title)?").font(.headline).accessibilityAddTraits(.isHeader)
                Text("\u{201C}\(naming.sample)\u{201D}").font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            TextField("Name", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            if !naming.likely.isEmpty || !naming.isMe {
                HStack(spacing: 6) {
                    ForEach(naming.likely, id: \.self) { person in
                        Button(person) { choose { meetings.nameLive(naming.voices, clicked: naming.clicked, person) } }
                            .accessibilityLabel("This is \(person)")
                    }
                    if !naming.isMe {
                        Button("This Is Me") { choose { meetings.liveIsMe(naming.voices, clicked: naming.clicked) } }
                    }
                }
                .controlSize(.small)
            }
            HStack {
                Text("Goes to everything this voice says, before and after.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { text = naming.current }
    }

    private func save() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        choose { meetings.nameLive(naming.voices, clicked: naming.clicked, text) }
    }

    private func choose(_ action: () -> Void) {
        action()
        dismiss()
    }
}

/// Under the title while recording: what to expect of the names.
struct LiveNamesNote: View {
    @EnvironmentObject private var settings: AppSettings
    let live: LiveNamer.View?

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var text: String {
        guard settings.liveNames, let live else {
            return "When the meeting ends, Sotto tells the voices apart and names the ones it has heard before."
        }
        if live.behind > 45 {
            return MeetingController.isStrained
                ? "Naming voices is paused while this Mac saves power or cools down. The recording is not affected."
                : "Names are catching up. The recording is not affected."
        }
        return "Names appear once Sotto is sure of a voice. Click a speaker to name one."
    }
}
