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
                .frame(minWidth: 220, idealWidth: 280, maxWidth: 320, maxHeight: .infinity)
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    @State private var naming: LiveNaming?

    var body: some View {
        let shown = meetings.shown(meeting)
        let name: (Meeting.Turn) -> Void = { naming = LiveNaming($0, in: shown, usual: meetings.usualPeople(for: meeting)) }
        VStack(alignment: .leading, spacing: 0) {
            // Outside of what can switch below: a half typed title stays.
            MeetingHeading(meeting: meeting, match: match)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 20)
                .layoutPriority(1)
            // In a small window with a warning and a question the top scrolls,
            // so that what is being said stays in sight.
            ViewThatFits(in: .vertical) {
                top(shown)
                ScrollView { top(shown) }
            }
            .layoutPriority(1)

            Divider()

            // A search result points at lines as they are saved, so those are shown uncut.
            let turns = Meeting.turns(match == nil ? shown.segments : meetings.wholeLines(meeting, shown.segments))
            Group {
                if turns.isEmpty {
                    ContentUnavailableView(
                        "Listening",
                        systemImage: "waveform",
                        description: Text("Each sentence appears here a moment after it is said."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    if let match {
                        MatchScroll(match: match, turns: turns) {
                            TranscriptLines(meeting: shown.meeting, turns: turns, match: match, live: shown.live != nil, name: name)
                                .padding(20)
                        }
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                TranscriptLines(meeting: shown.meeting, turns: turns, live: shown.live != nil, name: name)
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
            .frame(minHeight: 130)
        }
        .sheet(item: $naming) { LiveNameForm(naming: $0) }
    }

    private func top(_ shown: (meeting: Meeting, segments: [MeetingSegment], live: LiveNamer.View?)) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            LiveNamesNote(live: shown.live)
            controls
            callAudioHelp
            if let live = shown.live, !live.askMe.isEmpty {
                WhichIsYours(
                    meeting: shown.meeting, choices: live.askMe, likely: nil,
                    sample: { live.sample(of: $0)?.text },
                    choose: { voice in
                        // The answer is about the line that was quoted.
                        meetings.liveIsMe(live.voices[voice] ?? [], clicked: live.sample(of: voice).flatMap { live.lineVoices[$0.id] })
                    }, none: { meetings.liveNoneIsMe() })
                    .padding(14)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            }
        }
        .padding([.horizontal, .bottom], 20)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        HStack(spacing: 18) {
            if let started = meetings.started {
                Text(started, style: .timer)
                    .font(.system(.title, design: .rounded).weight(.medium).monospacedDigit())
                    .foregroundStyle(Theme.recording)
                    .frame(minWidth: 76, alignment: .leading)
                    .accessibilityLabel("Recording time")
                    .accessibilityValue(Text(started, style: .timer))
            }
            VStack(alignment: .leading, spacing: 6) {
                LevelBars(levels: meetings.levels)
            }
            .frame(maxWidth: 260)
            Spacer()
            Button {
                meetings.stop()
            } label: {
                Label("Stop Meeting", systemImage: "stop.fill")
            }
            .fixedSize()
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Theme.recording)
        }
    }

    @ViewBuilder private var callAudioHelp: some View {
        if meetings.isMicrophoneDown {
            Label("Your microphone stopped, so what you say is not being recorded. Sotto keeps trying to start it again.", systemImage: "mic.slash")
                .font(.callout)
                .foregroundStyle(Theme.warning)
        }
        if let problem = meetings.captureProblem {
            Label(meetings.isMicrophoneDown ? problem : "\(problem) Your microphone is still being recorded.", systemImage: "exclamationmark.triangle")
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
        if !Practice.isOn, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct LevelBars: View {
    @ObservedObject var levels: MeetingLevels

    var body: some View {
        LevelBar(label: "You", level: levels.mic)
        LevelBar(label: "Call", level: levels.system)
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
    /// A finished meeting's names can be changed right where they stand.
    var editable = false
    /// Names that are still being worked out, while the meeting runs.
    var live = false
    var name: ((Meeting.Turn) -> Void)?

    var body: some View {
        let speakers = turns.reduce(into: [String]()) { if !$0.contains($1.speaker) { $0.append($1.speaker) } }
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(turns) { turn in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(formatClock(turn.start))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(width: 44, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        if live {
                            LiveSpeakerLabel(meeting: meeting, turn: turn, name: name)
                        } else {
                            SpeakerLabel(meeting: meeting, turn: turn, speakers: speakers, editable: editable)
                        }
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
    /// The call just ended and the voices are being gone over once more:
    /// the names from the call stay on screen until that is done.
    private var isSettling: Bool { meetings.liveID == meeting.id }

    var body: some View {
        let shownNow = meetings.shown(meeting).segments
        let turns = Meeting.turns(match == nil ? shownNow : meetings.wholeLines(meeting, shownNow))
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
                if let error = meeting.error, meeting.status.isFinished {
                    HStack(alignment: .firstTextBaseline) {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Theme.warning)
                        if meeting.details.missed != nil {
                            Spacer()
                            Button("Try Again") { Task { await meetings.transcribeMissed(meeting.id) } }
                                .disabled(models.speech != .ready || meetings.working[meeting.id] != nil)
                                .help(models.speech == .ready ? "Transcribes what is missing from the kept recording" : "Needs the speech model")
                        }
                    }
                }
                if let problem = meetings.exportProblem[meeting.id] {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                }
                if !turns.isEmpty {
                    notes
                    if !isSettling { VoicesCard(meeting: meeting).matchAnchor(MatchFocus.anchor("voices")) }
                    transcript(turns)
                }
                ViewThatFits(in: .horizontal) {
                    HStack {
                        if !turns.isEmpty { exports }
                        Spacer(minLength: 8)
                        delete
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { exports }
                        delete
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Delete this meeting?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                meetings.delete(meeting.id)
                onDelete()
            }
        } message: {
            Text(meetings.deleteMessage(meeting))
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
                            .fixedSize()
                            .disabled(busy || models.polish != .ready)
                            .help("Write the notes again, for example after naming the speakers")
                        CopyButton(what: "notes") { MeetingsView.plainNotes(text) }
                    }
                    if !busy, let warning = notesWarning {
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(Theme.warning)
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

    /// Notes that are there, but not up to date.
    private var notesWarning: String? {
        if let problem = meetings.notesProblem[meeting.id] { return "\(problem) These are the ones from before." }
        guard meeting.details.notesStale == true else { return nil }
        return "Something changed since these were written. They are written again once the polish model is ready."
    }

    private var notesHint: String {
        if let problem = meetings.notesProblem[meeting.id] { return problem }
        if models.polish != .ready { return "Notes are written by the polish model. Load it under Settings, Cleanup." }
        return "A summary, decisions and action items, written on this Mac."
    }

    // MARK: Transcript

    @ViewBuilder private var exports: some View {
        CopyButton(what: "meeting for an AI assistant", title: "Copy for AI") {
            meetings.markdown(meeting.id) ?? ""
        }
        .fixedSize()
        .help("Copies the notes and the full named transcript as Markdown, ready to paste into an assistant")
        Button("Save as Markdown…") { saveMarkdown() }.fixedSize()
    }

    private var delete: some View {
        Button("Delete", role: .destructive) { confirmDelete = true }.fixedSize()
    }

    private func transcript(_ turns: [Meeting.Turn]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                BlockTitle(title: "Transcript", caption: "Exactly what the speech model heard. Click a name to change who said it.") {
                    if !isSettling { UndoCorrection(meeting: meeting) }
                    CopyButton(what: "transcript") { meeting.transcript(segments, timestamps: true) }
                }
                TranscriptLines(meeting: meetings.shown(meeting).meeting, turns: turns, match: match, editable: meetings.canCorrect(meeting), live: isSettling)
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
                .matchAnchor(MatchFocus.anchor("note:\(index)"))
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
            .sorted { (($0.knowsVoice ? 0 : 1), $0.text.lowercased()) < (($1.knowsVoice ? 0 : 1), $1.text.lowercased()) }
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
                                Label(person.text, systemImage: person.knowsVoice ? "waveform" : "person")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(person.knowsVoice ? "Add to this meeting. Sotto knows this voice." : "Add to this meeting")
                        }
                    }
                }
            }
            Text("Names help Sotto match each voice to a person. They are a hint, not a limit: anyone else who talks for more than a few seconds gets a voice of their own.")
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
