import SwiftUI

/// Who is who in a finished meeting: every voice with its name, how sure the
/// name is, and the ways to fix it.
struct VoicesCard: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var settings: AppSettings
    let meeting: Meeting
    @State private var confirmAgain = false

    private var segments: [MeetingSegment] { store.segments(of: meeting.id) }

    /// "Me" first, then everyone in the order they are first heard.
    private var speakers: [String] {
        var out: [String] = []
        for segment in segments.spoken where !out.contains(segment.speaker) { out.append(segment.speaker) }
        return out.filter { $0 == MeetingSegment.me } + out.filter { $0 != MeetingSegment.me }
    }

    var body: some View {
        let speakers = self.speakers
        let words = Dictionary(segments.spoken.map { ($0.speaker, $0.text.wordCount) }, uniquingKeysWith: +)
        let total = max(1, words.values.reduce(0, +))
        Card {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Voices").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 12)
                        UndoCorrection(meeting: meeting)
                        if meetings.canSeparateAgain(meeting) {
                            Button("Tell Apart Again") { confirmAgain = true }
                                .fixedSize()
                                .help("Listens to the saved recording again")
                        }
                    }
                    // Its own line, or two buttons leave it a few letters wide.
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
                let choices = meetings.voicesToChoose(meeting)
                if !choices.isEmpty {
                    WhichIsYours(
                        meeting: meeting, choices: choices, likely: meeting.details.likelyMe,
                        sample: { sample(of: $0) },
                        choose: { meetings.mergeVoices(meeting.id, $0, into: MeetingSegment.me) },
                        none: { meetings.noneIsMe(meeting.id) })
                    Divider()
                }
                ForEach(speakers, id: \.self) { speaker in
                    VoiceRow(
                        meeting: meeting, speaker: speaker, others: speakers.filter { $0 != speaker },
                        share: Double(words[speaker] ?? 0) / Double(total), sample: choices.contains(speaker) ? nil : sample(of: speaker),
                        waiting: waiting)
                }
                if let offer = meetings.earlierOffer, offer.meetingID == meeting.id {
                    Divider()
                    EarlierRow(offer: offer)
                }
            }
        }
        .disabled(!meetings.canCorrect(meeting))
        .confirmationDialog("Tell the voices apart again?", isPresented: $confirmAgain) {
            Button("Tell Apart Again") { Task { await meetings.separateAgain(meeting.id) } }
        } message: {
            Text("Sotto listens to the saved recording again. Names you gave are kept where the same voice is found again. Single lines you moved to somebody else or confirmed are decided again, lines you said are yours stay yours. This cannot be undone.")
        }
    }

    private var caption: String {
        if !meetings.voicesToChoose(meeting).isEmpty { return "Told apart by how they sound." }
        if meeting.details.meByVoice != true, store.ownerVoice.profile == nil {
            return settings.learnOwnVoice
                ? "Sotto does not know your voice yet, so a single voice at your microphone counts as you. It learns your voice as you dictate."
                : "Sotto does not know your voice, so a single voice at your microphone counts as you. Settings, Meetings can teach it."
        }
        return "Told apart by how they sound. A name you give is remembered for the next meeting."
    }

    /// People expected in the meeting that no voice has been given to yet.
    private var waiting: [String] {
        let book = meetings.book
        let taken = speakers.map { meeting.name(for: $0) } + (meeting.details.suggestions?.values.map(\.name) ?? [])
        return meeting.details.people.filter { name in !taken.contains { book.same($0, name) } }
    }

    /// Something this voice said, long enough to tell who it is.
    private func sample(of key: String) -> String? {
        let lines = meeting.marked(segments).spoken.filter { $0.speaker == key }.map(\.text)
        return lines.first { $0.wordCount >= 8 } ?? lines.max { $0.count < $1.count }
    }
}

/// Asked once, when several people share the microphone and Sotto does not
/// know the user's voice yet: which of these are you?
struct WhichIsYours: View {
    let meeting: Meeting
    let choices: [String]
    let likely: String?
    let sample: (String) -> String?
    let choose: (String) -> Void
    let none: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Which voice is yours?").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Several people used your microphone. Pick yourself once, and Sotto knows your voice from then on.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(choices, id: \.self) { voice in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(meeting.name(for: voice)).font(.subheadline.weight(.semibold))
                            if voice == likely {
                                Text("sounds most like your dictations").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let line = sample(voice) {
                            Text("\u{201C}\(line)\u{201D}").font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 8)
                    Button("This Is Me") { choose(voice) }
                        .accessibilityLabel("\(meeting.name(for: voice)) is me")
                }
            }
            Button("None of These Is Me", action: none)
                .buttonStyle(.link)
        }
    }
}

private struct VoiceRow: View {
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var navigation: DashboardNavigation
    let meeting: Meeting
    let speaker: String
    let others: [String]
    let share: Double
    let sample: String?
    let waiting: [String]

    @State private var text = ""
    @FocusState private var focused: Bool

    private var isMe: Bool { speaker == MeetingSegment.me }
    private var given: String { meeting.details.speakerNames[speaker] ?? "" }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(statusBeside: true)
            row(statusBeside: false)
        }
    }

    /// In a narrow window the status moves under the name instead of being cut off.
    private func row(statusBeside: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                TextField(isMe ? "Me" : meeting.unnamed(speaker), text: $text)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .focused($focused)
                    .onAppear { text = given }
                    // Undo, a merge or an accepted guess changes the name from outside.
                    .onChange(of: given) { old, new in if !focused || text == old { text = new } }
                    .onChange(of: focused) { _, now in if !now { commit() } }
                    .onSubmit(commit)
                    .accessibilityLabel("Name for \(meeting.unnamed(speaker))")
                if statusBeside { NameStatus(meeting: meeting, speaker: speaker).fixedSize() }
                Spacer(minLength: 8)
                Text(share, format: .percent.precision(.fractionLength(0)))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("Share of the words")
                    .accessibilityLabel("\(Int((share * 100).rounded())) percent of the words")
                Menu {
                    if !SearchIndex.Person(id: "", name: meeting.name(for: speaker)).isPlaceholder {
                        Button(isMe ? "Open Your Page" : "Open \(meeting.name(for: speaker))\u{2019}s Page") {
                            navigation.openPerson(named: meeting.name(for: speaker))
                        }
                        Divider()
                    }
                    if !isMe {
                        Button("This Is Me") { meetings.mergeVoices(meeting.id, speaker, into: MeetingSegment.me) }
                    }
                    if !others.isEmpty {
                        Menu("Same Person As") {
                            ForEach(others.filter { $0 != MeetingSegment.me }, id: \.self) { other in
                                Button(meeting.name(for: other)) { meetings.mergeVoices(meeting.id, speaker, into: other) }
                            }
                        }
                        .disabled(others.allSatisfy { $0 == MeetingSegment.me })
                    }
                    if !given.isEmpty {
                        Divider()
                        Button("Remove Name") { meetings.setSpeakerName(meeting.id, speaker: speaker, name: "") }
                    }
                } label: {
                    // On the label itself: macOS leaves out a label set on the menu.
                    Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
                        .accessibilityLabel("More for \(meeting.name(for: speaker))")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            if !statusBeside { NameStatus(meeting: meeting, speaker: speaker) }
            if needsHelp {
                if let sample {
                    Text("\u{201C}\(sample)\u{201D}")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(minWidth: 0, idealWidth: 300, maxWidth: .infinity, alignment: .leading)
                }
                if !waiting.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(waiting.prefix(5), id: \.self) { person in
                            Button(person) { meetings.setSpeakerName(meeting.id, speaker: speaker, name: person) }
                                .controlSize(.small)
                                .accessibilityLabel("\(meeting.unnamed(speaker)) is \(person)")
                        }
                    }
                }
            }
        }
    }

    /// Nobody named this voice and Sotto has no guess either.
    private var needsHelp: Bool {
        if case .unknown = meeting.nameSource(for: speaker) { return true }
        return false
    }

    private func commit() {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines) != given else { return }
        meetings.setSpeakerName(meeting.id, speaker: speaker, name: text)
    }
}

/// Says where a name comes from: you, a voice Sotto is sure of, or a guess to answer.
private struct NameStatus: View {
    @EnvironmentObject private var meetings: MeetingController
    let meeting: Meeting
    let speaker: String

    var body: some View {
        switch meeting.nameSource(for: speaker) {
        case .given:
            if speaker == MeetingSegment.me, (meeting.details.speakerNames[speaker] ?? "").isEmpty {
                let chosen = !(meeting.details.markedMine ?? []).isEmpty
                Label(chosen ? "Picked by you" : "From your microphone", systemImage: chosen ? "checkmark" : "mic")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label("Named by you", systemImage: "checkmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .recognized:
            HStack(spacing: 8) {
                Label("Recognized by voice", systemImage: "waveform.badge.checkmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if speaker != MeetingSegment.me {
                    Button("Confirm") {
                        meetings.setSpeakerName(meeting.id, speaker: speaker, name: meeting.name(for: speaker))
                    }
                    .controlSize(.small)
                    .help("Says this name is right, so Sotto learns from this meeting too")
                }
            }
        case .suggested(let suggestion):
            HStack(spacing: 6) {
                Text("Is this \(suggestion.name)?")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Button("Yes") { meetings.acceptSuggestion(meeting.id, speaker: speaker) }
                    .controlSize(.small)
                    .accessibilityLabel("Yes, this is \(suggestion.name)")
                Button("No") { meetings.rejectSuggestion(meeting.id, speaker: speaker) }
                    .controlSize(.small)
                    .accessibilityLabel("No, this is not \(suggestion.name)")
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(.secondary)
                    .help(suggestion.explanation)
                    .accessibilityLabel(suggestion.explanation)
            }
        case .unknown:
            EmptyView()
        }
    }
}

/// Takes back the last correction. Shown wherever corrections are made.
struct UndoCorrection: View {
    @EnvironmentObject private var meetings: MeetingController
    let meeting: Meeting

    var body: some View {
        if let last = meetings.corrections[meeting.id]?.last {
            Button {
                meetings.undoCorrection(meeting.id)
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .help("Takes back \u{201C}\(last.title)\u{201D} and what it taught Sotto")
            .accessibilityLabel("Undo \(last.title)")
        }
    }
}

private struct EarlierRow: View {
    @EnvironmentObject private var meetings: MeetingController
    let offer: EarlierOffer

    var body: some View {
        let count = offer.places.count
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(offer.name) also seems to talk in \(count == 1 ? "an earlier meeting" : "\(count) earlier meetings").")
                Text("Only the name changes there. Lines, notes and Markdown files stay as they are.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Not Now") { meetings.earlierOffer = nil }
            Button("Name There Too") { meetings.acceptEarlier() }
        }
    }
}

/// The name above a turn in the transcript. In a finished meeting it is a
/// menu: change who said this, or everything by this voice.
struct SpeakerLabel: View {
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var navigation: DashboardNavigation
    let meeting: Meeting
    let turn: Meeting.Turn
    /// Everyone in the transcript.
    let speakers: [String]
    let editable: Bool
    @State private var naming: Naming?
    @State private var name = ""
    /// The lines the name is for.
    @State private var asked: [String] = []

    private enum Naming: String, Identifiable {
        case line, voice
        var id: String { rawValue }
    }

    var body: some View {
        if editable {
            HStack(spacing: 6) {
                Menu {
                    if hasPage {
                        Button("Open \(pageName)") { navigation.openPerson(named: meeting.name(for: turn.speaker)) }
                    }
                    if isUnsure {
                        Section("Too few words to be sure") {
                            Button("Yes, This Is \(meeting.name(for: voice))") { meetings.moveLines(meeting.id, turn.segments, to: voice) }
                        }
                    }
                    Section("This part was said by") {
                        people(turn.segments)
                        if turn.lines.count > 1 {
                            // Somebody's few words can sit in the middle of what another person says.
                            Menu("Only One Line of It") {
                                ForEach(turn.lines) { line in
                                    Menu(excerpt(line)) { people([line.id]) }
                                }
                            }
                        }
                    }
                    if !isUnsure { Section("Everything by \(meeting.name(for: turn.speaker))") {
                        Button("Change Name…") { ask(.voice) }
                        if turn.speaker != MeetingSegment.me {
                            Button("Was Said by Me") { meetings.mergeVoices(meeting.id, turn.speaker, into: MeetingSegment.me) }
                        }
                        ForEach(others.filter { $0 != MeetingSegment.me }, id: \.self) { other in
                            Button("Was Said by \(meeting.name(for: other))") {
                                meetings.mergeVoices(meeting.id, turn.speaker, into: other)
                            }
                        }
                    } }
                } label: {
                    Text(shortName)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityLabel("Said by \(meeting.name(for: turn.speaker)). Change who said this")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .tint(turn.speaker == MeetingSegment.me ? Theme.accent : Color.primary)
                .help("Change who said this")
                // Above the name, so the words it is about stay in sight.
                .popover(item: $naming, arrowEdge: .top) { target in namePopover(target) }
                sureness
            }
        } else {
            Text(meeting.name(for: turn.speaker))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(turn.speaker == MeetingSegment.me ? Theme.accent : Color.primary)
        }
    }

    /// Everyone these lines can go to.
    @ViewBuilder private func people(_ lines: [String]) -> some View {
        ForEach(others, id: \.self) { other in
            Button(meeting.name(for: other)) { meetings.moveLines(meeting.id, lines, to: other) }
        }
        // By name, not by key: the first voice at the microphone may have been named as somebody else.
        if !others.contains(where: isMe), !isMe(voice) {
            Button("Me") { meetings.moveLines(meeting.id, lines, to: nil, name: "me") }
        }
        Button("Someone Else…") { ask(.line, lines) }
    }

    private func isMe(_ speaker: String) -> Bool {
        speaker == MeetingSegment.me && (meeting.details.speakerNames[speaker] ?? "").isEmpty
    }

    private func excerpt(_ line: MeetingSegment) -> String {
        "\u{201C}" + (line.text.count > 48 ? line.text.prefix(48).trimmingCharacters(in: .whitespaces) + "\u{2026}" : line.text) + "\u{201D}"
    }

    /// A small mark for names nobody typed.
    @ViewBuilder private var sureness: some View {
        switch meeting.nameSource(for: turn.speaker) {
        case .recognized where turn.speaker != MeetingSegment.me:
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

    /// A menu does not shrink with the window, so a very long name is cut here.
    private var shortName: String {
        let name = meeting.name(for: turn.speaker)
        return name.count > 34 ? name.prefix(32).trimmingCharacters(in: .whitespaces) + "\u{2026}" : name
    }

    private var hasPage: Bool { !SearchIndex.Person(id: "", name: meeting.name(for: turn.speaker)).isPlaceholder }
    private var pageName: String {
        turn.speaker == MeetingSegment.me ? "Your Page" : "\(meeting.name(for: turn.speaker))\u{2019}s Page"
    }
    /// The voice this went to, without the mark for a doubtful line.
    private var voice: String { Self.voice(turn.speaker) }
    private var isUnsure: Bool { voice != turn.speaker }
    private static func voice(_ speaker: String) -> String {
        speaker.hasSuffix(MeetingSegment.maybe) ? String(speaker.dropLast(MeetingSegment.maybe.count)) : speaker
    }
    private var others: [String] {
        speakers.map(Self.voice).reduce(into: []) { if $1 != voice, !$0.contains($1) { $0.append($1) } }
    }

    private func ask(_ what: Naming, _ lines: [String] = []) {
        asked = lines
        name = what == .voice ? meeting.details.speakerNames[turn.speaker] ?? "" : ""
        naming = what
    }

    private func namePopover(_ target: Naming) -> some View {
        HStack(spacing: 8) {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
                .onSubmit { save(target) }
            Button("Save") { save(target) }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(12)
    }

    private func save(_ target: Naming) {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        naming = nil
        switch target {
        case .line:
            // A name that is already in the meeting is that voice, not a new one.
            let known = ((isUnsure ? [voice] : []) + others).first { VocabularyText.key(meeting.name(for: $0)) == VocabularyText.key(name) }
            meetings.moveLines(meeting.id, asked, to: known, name: name)
        case .voice:
            meetings.setSpeakerName(meeting.id, speaker: turn.speaker, name: name)
        }
    }
}

extension NameSuggestion {
    /// Why Sotto asks.
    var explanation: String {
        switch reason {
        case .voice: return "Sounds like \(name), but Sotto is not sure."
        case .introduced: return "Someone with this voice said: \u{201C}\(quote ?? name)\u{201D}"
        case .addressed: return "This voice answered after: \u{201C}\(quote ?? name)\u{201D}"
        case .lastOne: return "\(name) is the only person you expected who has no voice yet."
        case .brief: return "Too few words to tell. This voice sounds most like \(name)."
        case .before: return "You called part of what this voice says \(name) before."
        }
    }
}

extension Meeting {
    /// What a voice is called before anyone names it.
    func unnamed(_ speaker: String) -> String {
        var plain = self
        plain.details.speakerNames = [:]
        return plain.name(for: speaker)
    }
}
