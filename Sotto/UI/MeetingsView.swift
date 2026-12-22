import AppKit
import SwiftUI

struct MeetingsView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var meetings: MeetingController

    @State var query = ""
    @State private var selection: String?
    @State private var planning = false
    @State private var found = SearchResults()

    private var isSearching: Bool { !SearchQuery(query).isEmpty }
    /// The best matching line of each meeting found, by meeting.
    private var hits: [String: SearchHit] {
        Dictionary(found.hits.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
    }
    private var results: [Meeting] {
        isSearching ? found.hits.compactMap { store.meeting($0.itemID) } : store.meetings
    }

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 260, idealWidth: 300, maxWidth: 400)
            detail
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Meetings")
        .searchable(text: $query, placement: .toolbar, prompt: "Search every meeting")
        .searches(query, SearchFilter(source: .meeting, onePerItem: true), limit: 500, into: $found)
        .onAppear {
            if selection == nil { selection = meetings.activeID ?? store.meetings.first?.id }
        }
        .onChange(of: meetings.activeID) { _, id in
            if let id { selection = id }
        }
    }

    private var sidebar: some View {
        let (results, hits) = (results, hits)
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    if meetings.isRecording { meetings.stop() } else { planning = true }
                } label: {
                    Label(
                        meetings.isRecording ? "Stop Meeting" : "New Meeting",
                        systemImage: meetings.isRecording ? "stop.fill" : "record.circle"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(meetings.isRecording ? Theme.recording : Theme.accent)
                .keyboardShortcut("r", modifiers: [.command])
                .help(meetings.isRecording ? "Stop recording and write the notes" : "Say who is on the call, then record your microphone and the call audio")
                .sheet(isPresented: $planning) { NewMeetingSheet() }

                if let problem = meetings.startProblem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                }
            }
            .padding(12)

            Divider()

            if results.isEmpty, isSearching, found.typed != query {
                // The answer is a moment away: no flash of "No matches".
                Color.clear
            } else if results.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "No meetings yet" : "No matches",
                    systemImage: query.isEmpty ? "person.2.wave.2" : "magnifyingglass",
                    description: Text(
                        query.isEmpty
                            ? "Start a meeting when a call begins. Sotto writes down both sides on this Mac."
                            : "No meeting matches \u{201C}\(query)\u{201D}."))
            } else {
                List(results, selection: $selection) { meeting in
                    MeetingRow(
                        meeting: meeting, live: meeting.id == meetings.activeID, working: meetings.working[meeting.id],
                        hit: isSearching ? hits[meeting.id] : nil)
                        .tag(meeting.id)
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = selection, let meeting = store.meeting(id) {
            FoundDetail(
                source: .meeting, itemID: meeting.id, hit: isSearching ? hits[id] : nil, text: query,
                filter: SearchFilter(source: .meeting)
            ) { selection = nil }
            .id(meeting.id)
        } else {
            ContentUnavailableView(
                "Select a meeting",
                systemImage: "text.bubble",
                description: Text("Notes and the full transcript, with who said what."))
        }
    }
}

private struct MeetingRow: View {
    let meeting: Meeting
    let live: Bool
    let working: String?
    /// The line that matches a search.
    var hit: SearchHit?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(meeting.unreadable ? "Encrypted with a different key" : hit?.highlightedTitle ?? AttributedString(meeting.title))
                .lineLimit(1)
            if let hit, hit.field != .title {
                VStack(alignment: .leading, spacing: 1) {
                    if hit.speaker != nil {
                        Text(hit.highlightedSpeaker + AttributedString(", \(formatClock(hit.start))"))
                            .font(.caption.weight(.semibold))
                    }
                    Text(hit.highlighted).font(.callout).lineLimit(3)
                    if let with = hit.highlightedWith {
                        Text(with).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            HStack(spacing: 6) {
                Text(meeting.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                if !live, meeting.duration > 0 { Text(formatDuration(meeting.duration)) }
                Spacer()
                if let remark = hit?.remark { StatusTag(text: remark, color: .secondary) }
                if live {
                    StatusTag(text: "Recording", color: Theme.recording)
                } else if working != nil || !meeting.status.isFinished {
                    StatusTag(text: "Working", color: .secondary)
                } else if meeting.status == .failed {
                    StatusTag(text: "No transcript", color: Theme.warning)
                } else if meeting.recovered {
                    StatusTag(text: "Recovered", color: Theme.accent)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

private struct StatusTag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

/// A text field that saves when Return is pressed or focus moves away, not on every key.
private struct CommitField: View {
    let prompt: String
    let value: String
    let commit: (String) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, text: $text)
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: value) { _, new in
                if !focused { text = new }
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit(text) }
            }
            .onSubmit { commit(text) }
    }
}

private struct MeetingHeading: View {
    @EnvironmentObject private var meetings: MeetingController
    let meeting: Meeting
    var match: MatchFocus?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CommitField(prompt: "Meeting title", value: meeting.title) { meetings.setTitle(meeting.id, $0) }
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .accessibilityLabel("Meeting title")
                .matchedField("title", match)
            HStack(spacing: 6) {
                Text("With")
                    .foregroundStyle(.secondary)
                CommitField(prompt: "Names, separated by commas", value: meeting.details.people.joined(separator: ", ")) {
                    meetings.setPeople(meeting.id, $0)
                }
                .textFieldStyle(.plain)
                .accessibilityLabel("People on the call")
                .matchedField("people", match)
            }
            .font(.callout)
        }
    }
}

// MARK: While recording

struct LiveMeeting: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var meetings: MeetingController
    let meeting: Meeting
    /// While a search result is shown, new lines do not scroll it away.
    var match: MatchFocus?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                MeetingHeading(meeting: meeting, match: match)
                Text("When the meeting ends, Sotto tells the voices on the call apart and names the ones it has heard before.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                controls
                callAudioHelp
            }
            .padding(20)

            Divider()

            let turns = Meeting.turns(store.segments(of: meeting.id))
            if turns.isEmpty {
                ContentUnavailableView(
                    "Listening",
                    systemImage: "waveform",
                    description: Text("Each sentence appears here a moment after it is said."))
            } else {
                if let match {
                    MatchScroll(match: match, turns: turns) {
                        TranscriptLines(meeting: meeting, turns: turns, match: match)
                            .padding(20)
                    }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            TranscriptLines(meeting: meeting, turns: turns)
                                .padding(20)
                            Color.clear.frame(height: 1).id("end")
                        }
                        .onChange(of: turns.last) { _, _ in
                            proxy.scrollTo("end", anchor: .bottom)
                        }
                        .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                    }
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 18) {
            if let started = meetings.started {
                Text(started, style: .timer)
                    .font(.system(.title, design: .rounded).weight(.medium).monospacedDigit())
                    .foregroundStyle(Theme.recording)
                    .frame(minWidth: 76, alignment: .leading)
                    .accessibilityLabel("Recording time")
            }
            VStack(alignment: .leading, spacing: 6) {
                LevelBar(label: "You", level: meetings.micLevel)
                LevelBar(label: "Call", level: meetings.systemLevel)
            }
            .frame(maxWidth: 260)
            Spacer()
            Button {
                meetings.stop()
            } label: {
                Label("Stop Meeting", systemImage: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Theme.recording)
        }
    }

    @ViewBuilder private var callAudioHelp: some View {
        if let problem = meetings.captureProblem {
            Label("\(problem) Your microphone is still being recorded.", systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(Theme.warning)
        } else if let started = meetings.started, !meetings.heardCall {
            TimelineView(.periodic(from: started, by: 5)) { context in
                if context.date.timeIntervalSince(started) >= 20 {
                    HStack(alignment: .firstTextBaseline) {
                        Label(
                            "Nothing heard from the call yet. If the other side is talking, allow Sotto to record system audio.",
                            systemImage: "speaker.slash"
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Settings") { MeetingsView.openSystemAudioSettings() }
                    }
                }
            }
        }
    }
}

extension MeetingsView {
    /// System Settings, Privacy & Security, Screen & System Audio Recording.
    static func openSystemAudioSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct LevelBar: View {
    let label: String
    let level: Float

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: max(4, proxy.size.width * CGFloat(level)))
                        .opacity(level > 0.02 ? 1 : 0)
                }
            }
            .frame(height: 5)
            .animation(.linear(duration: 0.1), value: level)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) audio level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }
}

// MARK: Transcript

private struct TranscriptLines: View {
    let meeting: Meeting
    let turns: [Meeting.Turn]
    var match: MatchFocus?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(turns) { turn in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(formatClock(turn.start))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(width: 44, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(meeting.name(for: turn.speaker))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(turn.speaker == MeetingSegment.me ? Theme.accent : Color.primary)
                        Text(match?.highlighted(turn) ?? AttributedString(turn.text))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .matchAnchors(match?.anchors(in: turn) ?? [])
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: After the call

struct MeetingDetail: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var models: ModelStatus

    let meeting: Meeting
    var match: MatchFocus?
    let onDelete: () -> Void
    @State private var confirmDelete = false

    private var segments: [MeetingSegment] { store.segments(of: meeting.id) }

    var body: some View {
        let turns = Meeting.turns(segments)
        MatchScroll(match: match, turns: turns) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    MeetingHeading(meeting: meeting, match: match)
                    Text(metaLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let working = meetings.working[meeting.id] {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(working)
                    }
                    .foregroundStyle(.secondary)
                }
                if let error = meeting.error, meeting.status == .failed {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                }
                if !turns.isEmpty {
                    notes
                    voices.id(MatchFocus.anchor("voices"))
                    transcript(turns)
                }
                HStack {
                    if !turns.isEmpty {
                        CopyButton(what: "meeting for an AI assistant", title: "Copy for AI") {
                            meetings.markdown(meeting.id) ?? ""
                        }
                        .help("Copies the notes and the full named transcript as Markdown, ready to paste into an assistant")
                        Button("Save as Markdown…") { saveMarkdown() }
                    }
                    Spacer()
                    Button("Delete", role: .destructive) { confirmDelete = true }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Delete this meeting?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                store.deleteMeeting(meeting.id)
                onDelete()
            }
        } message: {
            Text("The notes, the transcript and any saved audio are removed from this Mac. Existing backups still contain them until they rotate out.")
        }
    }

    private var metaLine: String {
        var parts = [meeting.createdAt.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute())]
        if meeting.duration > 0 { parts.append(formatDuration(meeting.duration)) }
        let words = segments.spoken.reduce(0) { $0 + $1.text.wordCount }
        if words > 0 { parts.append("\(words.formatted()) words") }
        if meeting.recovered { parts.append("recovered after a crash") }
        if meeting.micFile != nil { parts.append("audio saved") }
        return parts.joined(separator: ", ")
    }

    // MARK: Notes

    @ViewBuilder private var notes: some View {
        let busy = meetings.working[meeting.id] != nil
        if let text = meeting.details.notes {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    BlockTitle(title: "Notes", caption: "Written on this Mac") {
                        Button("Write Again") { meetings.rewriteNotes(meeting.id) }
                            .disabled(busy || models.polish != .ready)
                            .help("Write the notes again, for example after naming the speakers")
                        CopyButton(what: "notes") { MeetingsView.plainNotes(text) }
                    }
                    NotesText(notes: text, match: match)
                }
            }
        } else if !busy {
            Card {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Notes").font(.headline)
                        Text(notesHint)
                            .font(.caption)
                            .foregroundStyle(meetings.notesProblem[meeting.id] == nil ? Color.secondary : Theme.warning)
                    }
                    Spacer()
                    Button("Write Notes") { meetings.rewriteNotes(meeting.id) }
                        .disabled(models.polish != .ready)
                }
            }
        }
    }

    private var notesHint: String {
        if let problem = meetings.notesProblem[meeting.id] { return "Notes could not be written. \(problem)" }
        if models.polish != .ready { return "Notes are written by the polish model. Load it under Settings, Cleanup." }
        return "A summary, decisions and action items, written on this Mac."
    }

    // MARK: Voices

    /// Voices Sotto told apart get a name here. "Me" and a single named guest need none.
    @ViewBuilder private var voices: some View {
        let keys = Array(Set(segments.spoken.map(\.speaker))).filter { $0 != MeetingSegment.me }.sorted()
        let recognized = Set(meeting.details.recognized ?? [])
        if keys.count > 1 || !recognized.isEmpty {
            // People expected on the call that no voice has been given to yet.
            let taken = Set(meeting.details.speakerNames.values.map(VocabularyText.key))
            let waiting = meeting.details.people.filter { !taken.contains(VocabularyText.key($0)) }
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    BlockTitle(
                        title: "Voices",
                        caption: "Sotto tells the voices on the call apart by how they sound. Name one and it is remembered for the next meeting."
                    ) { EmptyView() }
                    ForEach(keys, id: \.self) { key in
                        let named = !(meeting.details.speakerNames[key] ?? "").isEmpty
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 10) {
                                Text(defaultName(key))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 84, alignment: .leading)
                                CommitField(prompt: "Name", value: meeting.details.speakerNames[key] ?? "") {
                                    meetings.setSpeakerName(meeting.id, speaker: key, name: $0)
                                }
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 200)
                                .accessibilityLabel("Name for \(defaultName(key))")
                                if recognized.contains(key) {
                                    Label("Recognized by voice", systemImage: "waveform.badge.checkmark")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .help("Sotto heard this voice in an earlier meeting. Change the name if it is wrong.")
                                } else if !named {
                                    ForEach(waiting, id: \.self) { person in
                                        Button(person) { meetings.setSpeakerName(meeting.id, speaker: key, name: person) }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .accessibilityLabel("\(defaultName(key)) is \(person)")
                                    }
                                }
                            }
                            if !named, let line = sample(of: key) {
                                Text("\u{201C}\(line)\u{201D}")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .padding(.leading, 94)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Something this voice said, long enough to tell who it is.
    private func sample(of key: String) -> String? {
        let lines = segments.spoken.filter { $0.speaker == key }.map(\.text)
        return lines.first { $0.wordCount >= 8 } ?? lines.max { $0.count < $1.count }
    }

    private func defaultName(_ key: String) -> String {
        var plain = meeting
        plain.details.speakerNames = [:]
        return plain.name(for: key)
    }

    // MARK: Transcript

    private func transcript(_ turns: [Meeting.Turn]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                BlockTitle(title: "Transcript", caption: "Exactly what the speech model heard") {
                    CopyButton(what: "transcript") { meeting.transcript(segments, timestamps: true) }
                }
                TranscriptLines(meeting: meeting, turns: turns, match: match)
            }
        }
    }
}

extension MeetingsView {
    /// Notes for the clipboard: headings on their own line, bullets as dashes.
    static func plainNotes(_ notes: String) -> String {
        var out: [String] = []
        for line in MeetingNotes.lines(notes) {
            switch line {
            case .heading(let text): out.append((out.isEmpty ? "" : "\n") + text)
            case .bullet(let text): out.append("- " + text)
            case .text(let text): out.append(text)
            }
        }
        return out.joined(separator: "\n")
    }
}

private struct NotesText: View {
    let notes: String
    var match: MatchFocus?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(MeetingNotes.lines(notes).enumerated()), id: \.offset) { index, line in
                let shown = match?.highlighted(line.text, line: "note:\(index)") ?? AttributedString(line.text)
                Group {
                    switch line {
                    case .heading:
                        Text(shown)
                            .font(.subheadline.weight(.semibold))
                            .padding(.top, index == 0 ? 0 : 8)
                            .accessibilityAddTraits(.isHeader)
                    case .bullet:
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\u{2022}").foregroundStyle(.secondary)
                            Text(shown).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    case .text:
                        Text(shown).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .id(MatchFocus.anchor("note:\(index)"))
            }
        }
        .textSelection(.enabled)
    }
}

private struct BlockTitle<Actions: View>: View {
    let title: String
    let caption: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            actions
        }
    }
}

extension MeetingDetail {
    func saveMarkdown() {
        guard let text = meetings.markdown(meeting.id) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = meeting.markdownFileName
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// Who is on the call, before it starts. Nothing here is required: Return starts the recording.
struct NewMeetingSheet: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var meetings: MeetingController
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var people = ""

    /// People in the Directory, the ones with a known voice first.
    private var known: [VocabularyTerm] {
        let chosen = Set(Meeting.parsePeople(people).map(VocabularyText.key))
        return store.terms.filter { $0.kind == .person && $0.enabled && !chosen.contains($0.key) }
            .sorted { (($0.voice == nil ? 1 : 0), $0.text.lowercased()) < (($1.voice == nil ? 1 : 0), $1.text.lowercased()) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New meeting").font(.title2.weight(.semibold))
            Form {
                TextField("Title", text: $title, prompt: Text("Optional"))
                TextField("With", text: $people, prompt: Text("Names, separated by commas"))
            }
            .formStyle(.grouped)
            if !known.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(known.prefix(12)) { person in
                            Button {
                                people = (Meeting.parsePeople(people) + [person.text]).joined(separator: ", ")
                            } label: {
                                Label(person.text, systemImage: person.voice == nil ? "person" : "waveform")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(person.voice == nil ? "Add to this meeting" : "Add to this meeting. Sotto knows this voice.")
                        }
                    }
                }
            }
            Text("Naming people now lets Sotto match each voice to a name. You can also add them during or after the call.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Start Recording") {
                    meetings.start(title: title, people: people)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            // A calendar meeting happening now fills in the fields.
            guard title.isEmpty, people.isEmpty, let now = AppModel.shared.watcher.currentCalendarMeeting() else { return }
            title = now.title
            people = now.people.joined(separator: ", ")
        }
    }
}

private struct CopyButton: View {
    let what: String
    var title = "Copy"
    let text: () -> String
    @State private var copied = false

    var body: some View {
        Button {
            OutputService.copy(text())
            copied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                copied = false
            }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .accessibilityLabel("Copy \(what)")
    }
}
