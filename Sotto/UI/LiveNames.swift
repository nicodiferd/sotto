import SwiftUI

extension MeetingController {
    /// A meeting as the screen should show it: with live names while it runs
    /// and until the pass after it is done, as saved otherwise.
    func shown(_ meeting: Meeting) -> (meeting: Meeting, segments: [MeetingSegment], live: LiveNamer.View?) {
        guard liveID == meeting.id, let view = liveView else { return (meeting, store.segments(of: meeting.id), nil) }
        var shown = meeting
        shown.details.speakerNames = view.names
        shown.details.recognized = view.names.keys.filter { !view.given.contains($0) && view.names[$0] != meeting.onlyTypedPerson }
        shown.details.suggestions = view.suggestions.mapValues { NameSuggestion(name: $0, reason: .voice) }
        shown.details.meByVoice = store.ownerVoice.profile != nil ? true : nil
        // A line may have been transcribed after the last look at the voices.
        let known = Set(view.segments.map(\.id))
        let latest = store.segments(of: meeting.id).filter { $0.start >= (view.segments.last?.start ?? 0) && !known.contains($0.id) }
        return (shown, view.segments + latest.map { line in
            var line = line
            line.speaker = LiveNamer.pending
            return line
        }, view)
    }
}

/// The name above a line while the meeting runs. Click it to say who this
/// is: the name goes to everything that voice said and will say.
struct LiveSpeakerLabel: View {
    @EnvironmentObject private var meetings: MeetingController
    let meeting: Meeting
    let speaker: String
    @State private var naming = false

    private var isMe: Bool { speaker == MeetingSegment.me }
    private var name: String { meeting.name(for: speaker) }

    var body: some View {
        if speaker == LiveNamer.pending {
            Text("\u{2026}")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityLabel("Speaker not known yet")
        } else {
            HStack(spacing: 6) {
                Button { naming = true } label: {
                    Text(name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isMe ? Theme.accent : isNamed ? Color.primary : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(isNamed ? "Change who this is" : "Say who this is")
                .accessibilityLabel("Said by \(name). \(isNamed ? "Change" : "Say") who this is")
                .popover(isPresented: $naming, arrowEdge: .bottom) {
                    LiveNameForm(meeting: meeting, speaker: speaker) { naming = false }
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

/// Who is this voice? One click for people who are expected, or type a name.
struct LiveNameForm: View {
    @EnvironmentObject private var meetings: MeetingController
    let meeting: Meeting
    let speaker: String
    let done: () -> Void
    @State private var text = ""

    /// The guess first, then people expected here that no voice has yet.
    private var likely: [String] {
        let taken = Set(meeting.details.speakerNames.values.map(VocabularyText.key))
        var names = meeting.details.suggestions?[speaker].map { [$0.name] } ?? []
        for person in meeting.details.people + meetings.usualPeople(for: meeting)
        where !taken.contains(VocabularyText.key(person)) && !names.contains(where: { VocabularyText.key($0) == VocabularyText.key(person) }) {
            names.append(person)
        }
        return Array(names.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who is this?").font(.headline).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                TextField("Name", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                    .onSubmit(save)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(likely, id: \.self) { person in
                    Button(person) { choose { meetings.nameLive(speaker, person) } }
                        .accessibilityLabel("This is \(person)")
                }
                if speaker != MeetingSegment.me {
                    Button("This Is Me") { choose { meetings.liveIsMe(speaker) } }
                }
            }
            .controlSize(.small)
            Text("The name goes to everything this voice says, before and after.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 270, alignment: .leading)
        .padding(14)
        .onAppear { text = meeting.details.speakerNames[speaker] ?? "" }
    }

    private func save() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        choose { meetings.nameLive(speaker, text) }
    }

    private func choose(_ action: () -> Void) {
        action()
        done()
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
        if live.behind > 45 { return "Names are catching up. The recording is not affected." }
        return "Names appear once Sotto is sure of a voice. Click a speaker to name one."
    }
}
