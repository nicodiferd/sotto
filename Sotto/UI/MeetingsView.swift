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
        .searchable(text: $query, placement: .toolbar, prompt: "Search meetings")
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
            PaneBar(inList: true) {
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
                    .tint(meetings.isRecording ? Theme.recording : Theme.accent)
                    .keyboardShortcut("r", modifiers: [.command])
                    .help(meetings.isRecording ? "Stop recording and write the notes" : "Say who is on the call, then record your microphone and the call")
                    .sheet(isPresented: $planning) { NewMeetingSheet() }

                    if let problem = meetings.startProblem { WarningLabel(problem).font(.caption) }
                }
            }

            if results.isEmpty, isSearching, found.typed != query {
                // The answer is a moment away: no flash of "No matches".
                Color.clear
            } else if results.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "No meetings yet" : "No matches",
                    systemImage: query.isEmpty ? "person.2.wave.2" : "magnifyingglass",
                    description: Text(
                        query.isEmpty
                            ? "Press New Meeting when a call starts."
                            : "No meeting has \u{201C}\(query)\u{201D}."))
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
        } else if !store.meetings.isEmpty, !results.isEmpty {
            ContentUnavailableView("Select a meeting", systemImage: "text.bubble")
        } else {
            // The list says that there is nothing: one message per screen.
            Color.clear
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
        VStack(alignment: .leading, spacing: 2) {
            Text(meeting.unreadable ? "Cannot be read with the current key" : hit?.highlightedTitle ?? AttributedString(meeting.title))
                .lineLimit(1)
            if let hit, hit.field != .title {
                VStack(alignment: .leading, spacing: 2) {
                    if hit.speaker != nil {
                        Text(hit.highlightedSpeaker + AttributedString(", \(formatClock(hit.start))"))
                            .font(.caption.weight(.semibold))
                    }
                    Text(hit.highlighted).font(.callout).lineLimit(3)
                    if let with = hit.highlightedWith {
                        Text(with).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .padding(.vertical, 2)
            }
            HStack(spacing: 8) {
                Text(MeetingsView.dayAndTime(meeting.createdAt)).lineLimit(1)
                if !live, working == nil, meeting.status.isFinished, meeting.duration > 0 { Text(formatLength(meeting.duration)).lineLimit(1).layoutPriority(1) }
                Spacer(minLength: 0)
                if let remark = hit?.remark { StatusTag(text: remark, color: .secondary) }
                if live {
                    StatusTag(text: "Recording", color: Theme.recording)
                } else if working != nil || !meeting.status.isFinished {
                    StatusTag(text: MeetingsView.short(working), color: .secondary)
                } else if meeting.status == .failed {
                    StatusTag(text: "No transcript", color: Theme.warning)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

extension MeetingsView {
    /// "Today, 6:21 PM", "Dec 28, 6:21 PM", and with the year when it is another one.
    static func dayAndTime(_ date: Date, now: Date = Date()) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        return Calendar.current.isDate(date, inSameDayAs: now) ? "Today, \(time)" : "\(shortDate(date, now: now)), \(time)"
    }

    /// What is being done to a meeting, short enough for a tag in the list.
    static func short(_ working: String?) -> String {
        guard let working = working?.trimmingCharacters(in: CharacterSet(charactersIn: ". \u{2026}")), !working.isEmpty else { return "Working" }
        let known = ["Finishing the transcript": "Transcribing", "Transcribing the rest": "Transcribing", "Identifying speakers": "Identifying", "Recovering this meeting": "Recovering"]
        return known[working] ?? working
    }
}

private struct StatusTag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            // Words in a colour that can be read on the tint.
            .foregroundStyle(color == Theme.accent ? Theme.accentText : color == Theme.recording ? Theme.recordingText : color)
    }
}

/// The transcript with the user's own notes next to it, or under it in a narrow
/// window. The same field in both places, so what is being typed stays.
private struct BesideOwnNotes: ViewModifier {
    let meetingID: String
    let isOn: Bool
    let isWide: Bool

    func body(content: Content) -> some View {
        if isOn {
            let layout = isWide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                OwnNotesField(meetingID: meetingID)
                    .frame(maxWidth: isWide ? 280 : .infinity, maxHeight: isWide ? .infinity : LiveMeeting.notesBelow)
            }
        } else {
            content
        }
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
        // One line, cut with dots at the edge. The whole of it is in the tooltip.
        TextField(prompt, text: $text)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(value)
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

private struct MeetingHeading<Actions: View>: View {
    @EnvironmentObject private var meetings: MeetingController
    let meeting: Meeting
    var match: MatchFocus?
    /// The line under the names: when it was, or what to expect of a running one.
    var meta: String?
    /// At the end of the title row.
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                CommitField(prompt: "Meeting title", value: meeting.title) { meetings.setTitle(meeting.id, $0) }
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Meeting title")
                    .matchedField("title", match, words: meeting.title)
                    .font(.title2.weight(.semibold))
                actions
            }
            HStack(spacing: 4) {
                Text("With")
                    .foregroundStyle(Theme.quiet)
                let people = meeting.details.people.joined(separator: ", ")
                CommitField(prompt: "Names, separated by commas", value: people) {
                    meetings.setPeople(meeting.id, $0)
                }
                .textFieldStyle(.plain)
                .accessibilityLabel("People on the call")
                .matchedField("people", match, words: people)
            }
            .font(.callout)
            if let meta {
                Text(meta)
                    .font(.callout)
                    .foregroundStyle(Theme.quiet)
            }
        }
    }
}

// MARK: While recording

struct LiveMeeting: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var captions: CaptionsController
    @EnvironmentObject private var meetings: MeetingController
    let meeting: Meeting
    /// While a search result is shown, new lines do not scroll it away.
    var match: MatchFocus?
    @State private var naming: LiveNaming?
    @EnvironmentObject private var settings: AppSettings
    @State private var size = CGSize.zero
    private var width: CGFloat { size.width }

    /// The room the top may take: the title above it and the least of the
    /// transcript and the notes below it always stay whole.
    private var topRoom: CGFloat {
        size.height > 0 ? Self.topRoom(height: size.height, notesBelow: settings.isOn(.ownNotes) && width < 640) : .infinity
    }
    /// How tall the top is when nothing cuts it.
    @State private var topHeight: CGFloat = 0
    @State private var choosing = false

    /// The least the transcript keeps, and what the notes under it get.
    static let leastTranscript: CGFloat = 130
    static let notesBelow: CGFloat = 110
    /// Title, names and the line under them, with the margin above.
    static let heading: CGFloat = 82

    static func topRoom(height: CGFloat, notesBelow: Bool) -> CGFloat {
        max(60, height - heading - leastTranscript - 1 - (notesBelow ? Self.notesBelow + 1 : 0))
    }

    /// What the top measured last and the room it had, for the self test:
    /// the top must be whole at the smallest window with everything in it.
    static var lastFit: (top: CGFloat, room: CGFloat)?

    var body: some View {
        let shown = meetings.shown(meeting)
        let name: (Meeting.Turn) -> Void = { naming = LiveNaming($0, in: shown, usual: meetings.usualPeople(for: meeting)) }
        VStack(alignment: .leading, spacing: 0) {
            // Outside of what can switch below: a half typed title stays.
            MeetingHeading(meeting: meeting, match: match, meta: LiveNamesNote.text(isOn: settings.liveNames, live: shown.live)) {
                // Beside the title at every width: the row of the clock has no room for it in a narrow window.
                if case .meeting = captions.kind, let window = AppModel.shared.captionsWindow {
                    Button("Captions") { window.toggle() }
                        .fixedSize()
                        .help("Show or hide captions")
                }
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 20)
                .layoutPriority(1)
            // In a small window with a warning and a question the top scrolls,
            // so that what is being said stays in sight. As tall as it is, where there is room.
            ScrollView {
                top(shown).background(GeometryReader { proxy in
                    Color.clear.onAppear { topHeight = proxy.size.height }.onChange(of: proxy.size.height) { _, new in topHeight = new }
                })
            }
            .scrollBounceBehavior(.basedOnSize)
            // May shrink to nothing, so the window can still be made small.
            .frame(minHeight: 0, maxHeight: min(topHeight, topRoom))
            .layoutPriority(1)
            .onChange(of: topHeight, initial: true) { _, _ in Self.lastFit = (topHeight, topRoom) }
            .onChange(of: size) { _, _ in Self.lastFit = (topHeight, topRoom) }

            Divider()

            // A search result points at lines as they are saved, so those are shown uncut.
            let turns = Meeting.turns(match == nil ? shown.segments : meetings.wholeLines(meeting, shown.segments))
            Group {
                if turns.isEmpty {
                    ContentUnavailableView("Listening", systemImage: "waveform")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    if let match {
                        MatchScroll(match: match, turns: turns) {
                            TranscriptLines(meeting: shown.meeting, turns: turns, match: match, live: shown.live != nil, name: name)
                                .padding(20)
                        }
                    } else {
                        FollowingScroll(newest: turns.last, staysPut: settings.isOn(.calmTranscript)) {
                            TranscriptLines(
                                meeting: shown.meeting, turns: turns, live: shown.live != nil, name: name, dictated: meetings.dictated(meeting),
                                bringBack: { meetings.bringBack(meeting.id, $0) }, marked: Meeting.marked(store.side(meeting.id).marks, in: shown.segments))
                                .padding(20)
                        }
                    }
                }
            }
            .frame(minHeight: Self.leastTranscript)
            .modifier(BesideOwnNotes(meetingID: meeting.id, isOn: settings.isOn(.ownNotes), isWide: width >= 640))
        }
        .background(GeometryReader { proxy in
            Color.clear.onAppear { size = proxy.size }.onChange(of: proxy.size) { _, new in size = new }
        })
        .sheet(item: $naming) { LiveNameForm(naming: $0) }
    }

    private func top(_ shown: (meeting: Meeting, segments: [MeetingSegment], live: LiveNamer.View?)) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            controls
            if let catchUp = meetings.catchUp, catchUp.meetingID == meeting.id {
                CatchUpCard(catchUp: catchUp) { row in
                    let said = shown.segments.filter { row.sources.contains($0.id) }
                    return said.isEmpty ? nil : said.map { "\(shown.meeting.name(for: $0.speaker)): \u{201C}\($0.text)\u{201D}" }.joined(separator: "\n")
                }
            }
            callAudioHelp
            if let live = shown.live, !live.askMe.isEmpty {
                // One line here, the choices in a popover: with them in the top,
                // a small window cut the question in half in the middle of a call.
                HStack(alignment: .firstTextBaseline) {
                    Text("Which one is you?").font(.headline)
                    Spacer(minLength: 12)
                    Button("Choose\u{2026}") { choosing = true }
                        .fixedSize()
                        .help("More than one person used your microphone")
                        .popover(isPresented: $choosing, arrowEdge: .bottom) {
                            WhichIsYours(
                                meeting: shown.meeting, choices: live.askMe, likely: nil,
                                sample: { live.sample(of: $0)?.text },
                                choose: { voice in
                                    choosing = false
                                    // The answer is about the line that was quoted.
                                    meetings.liveIsMe(live.voices[voice] ?? [], clicked: live.sample(of: voice).flatMap { live.lineVoices[$0.id] })
                                },
                                none: {
                                    choosing = false
                                    meetings.liveNoneIsMe()
                                })
                                .padding(12)
                                .frame(width: 340)
                        }
                }
            }
        }
        .padding([.horizontal, .bottom], 20)
        .padding(.top, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        // Stop Meeting is above the list, in reach whichever meeting is open.
        HStack(spacing: 12) {
            if let started = meetings.started {
                Text(started, style: .timer)
                    .font(.system(.title2, design: .rounded).weight(.medium).monospacedDigit())
                    .foregroundStyle(Theme.recording)
                    .frame(minWidth: 64, alignment: .leading)
                    .accessibilityLabel("Recording time")
                    .accessibilityValue(Text(started, style: .timer))
            }
            VStack(alignment: .leading, spacing: 4) {
                LevelBars(levels: meetings.levels)
            }
            .frame(maxWidth: 160)
            Spacer(minLength: 0)
            if settings.isOn(.catchUp) {
                Button("Catch Me Up") { meetings.catchMeUp() }
                    .fixedSize()
                    .disabled(meetings.catchUp?.state == .reading)
                    .help("Sums up the last ten minutes")
            }
        }
    }

    @ViewBuilder private var callAudioHelp: some View {
        if meetings.isMicrophoneDown {
            WarningLabel("Your microphone stopped. Your side is not being recorded. Trying again.", symbol: "mic.slash")
                .font(.callout)
        }
        if let problem = meetings.captureProblem {
            WarningLabel(problem, symbol: "speaker.slash")
                .font(.callout)
        } else if meetings.isCallSilent, !meetings.mayNeedPermission {
            Text("\(MeetingController.nothingYet).").font(.callout).foregroundStyle(Theme.quiet)
        } else if meetings.isCallSilent {
            HStack(alignment: .firstTextBaseline) {
                WarningLabel("Nothing from the call yet. If they are talking, let Sotto record system audio.", symbol: "speaker.slash")
                    .font(.callout)
                Spacer(minLength: 12)
                Button("Open Settings") { MeetingsView.openSystemAudioSettings() }.fixedSize()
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
        LevelBar(label: "Me", level: levels.mic)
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
    /// Dictations that were left out, and what brings them back.
    var dictated: [MeetingSegment] = []
    var bringBack: ([String]) -> Void = { _ in }
    /// Lines the user marked in the captions, and what takes a mark away.
    var marked: Set<String> = []
    var unmark: (([String]) -> Void)?

    private func text(_ turn: Meeting.Turn) -> AttributedString {
        if let match { return match.highlighted(turn) }
        guard turn.lines.contains(where: { marked.contains($0.id) }) else { return AttributedString(turn.text) }
        return turn.lines.enumerated().reduce(into: AttributedString()) { out, entry in
            if entry.offset > 0 { out += AttributedString(" ") }
            var line = AttributedString(entry.element.text)
            if marked.contains(entry.element.id) { line.backgroundColor = Theme.match }
            out += line
        }
    }

    @ViewBuilder private func bookmark(_ turn: Meeting.Turn) -> some View {
        let lines = turn.lines.map(\.id).filter(marked.contains)
        if !lines.isEmpty {
            Button { unmark?(lines) } label: { Image(systemName: "bookmark.fill").foregroundStyle(Theme.accentText) }
                .buttonStyle(.plain)
                .disabled(unmark == nil)
                .help(unmark == nil ? "Marked in the captions" : "Marked in the captions. Click to take the mark away")
                .accessibilityLabel("Marked in the captions")
        }
    }

    /// What was dictated between this turn and the next.
    private func left(after start: Double, before next: Double?) -> [MeetingSegment] {
        dictated.filter { $0.start >= start && $0.start < next ?? .infinity }
    }

    @ViewBuilder private func note(_ lines: [MeetingSegment]) -> some View {
        if !lines.isEmpty { DictatedNote(lines: lines) { bringBack(lines.map(\.id)) } }
    }

    var body: some View {
        let next = Dictionary(zip(turns, turns.dropFirst()).map { ($0.id, $1.start) }, uniquingKeysWith: { first, _ in first })
        let speakers = turns.reduce(into: [String]()) { if !$0.contains($1.speaker) { $0.append($1.speaker) } }
        LazyVStack(alignment: .leading, spacing: 12) {
            if !dictated.isEmpty { note(left(after: -1, before: turns.first?.start)) }
            ForEach(turns) { turn in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    // The times start on the card's text edge, under its title.
                    HStack(spacing: 4) {
                        Text(formatClock(turn.start)).foregroundStyle(Theme.quiet)
                        bookmark(turn)
                        Spacer(minLength: 0)
                    }
                    .font(.caption.monospacedDigit())
                    .frame(width: marked.isEmpty ? 44 : 60, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        if live {
                            LiveSpeakerLabel(meeting: meeting, turn: turn, name: name)
                        } else {
                            SpeakerLabel(meeting: meeting, turn: turn, speakers: speakers, editable: editable)
                        }
                        Text(text(turn))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .matchAnchors(match?.anchors(in: turn) ?? [])
                    }
                }
                if !dictated.isEmpty { note(left(after: turn.start, before: next[turn.id])) }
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
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: DashboardNavigation
    @State private var confirmDelete = false
    /// The lines behind a note that was clicked.
    @State private var quoted: MatchFocus?
    @State private var showsVoices = false

    private var segments: [MeetingSegment] { store.segments(of: meeting.id) }
    /// The call just ended and the voices are being gone over once more:
    /// the names from the call stay on screen until that is done.
    private var isSettling: Bool { meetings.liveID == meeting.id }

    var body: some View {
        let shownNow = meetings.shown(meeting).segments
        let match = quoted ?? self.match
        let turns = Meeting.turns(match == nil ? shownNow : meetings.wholeLines(meeting, shownNow))
        let isNew = settings.isOn(.meetingPage)
        page(turns, match, isNew)
        .onChange(of: self.match) { _, _ in quoted = nil }
        .confirmationDialog("Delete this meeting?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                meetings.delete(meeting.id)
                onDelete()
            }
        } message: {
            Text(meetings.deleteMessage(meeting))
        }
    }

    /// What is done to the whole meeting, beside its title. Each text has its own Copy.
    @ViewBuilder private func more(hasText: Bool) -> some View {
        MoreMenu("this meeting") {
            if hasText {
                Button("Copy for AI") { OutputService.copy(meetings.markdown(meeting.id) ?? "") }
                Button("Save as Markdown\u{2026}") { saveMarkdown() }
                Divider()
            }
            Button("Delete\u{2026}", role: .destructive) { confirmDelete = true }
        }
    }

    /// Goes to the lines behind a note, and back to the notes with the back button.
    private func show(_ lines: [String]) {
        let there = Set(meetings.shown(meeting).segments.map(\.id))
        let known = lines.filter(there.contains)
        guard let first = known.first else { return }
        quoted = MatchFocus(query: SearchQuery(), lines: Set(known), line: first, isCited: true, step: (quoted?.step ?? 0) + 1)
    }

    private func page(_ turns: [Meeting.Turn], _ match: MatchFocus?, _ isNew: Bool) -> some View {
        MatchScroll(match: match, turns: turns) {
            VStack(alignment: .leading, spacing: isNew ? 20 : 18) {
                MeetingHeading(meeting: meeting, match: match, meta: isNew ? metaLine : oldMetaLine) {
                    if isNew { more(hasText: !turns.isEmpty || meeting.details.notes != nil) }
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
                        WarningLabel(MeetingsView.plain(error))
                        if meeting.details.missed != nil {
                            Spacer(minLength: 12)
                            Button("Try Again") { Task { await meetings.transcribeMissed(meeting.id) } }
                                .fixedSize()
                                .disabled(models.speech != .ready || meetings.working[meeting.id] != nil)
                                .help(models.speech == .ready ? "Transcribes the rest from the recording" : "Needs the speech model")
                        }
                    }
                }
                if let problem = meetings.exportProblem[meeting.id] { WarningLabel(problem) }
                // What was typed is there also when nothing was heard.
                if !turns.isEmpty || meeting.details.notes != nil {
                    if meeting.details.notes != nil, settings.isOn(.checkedNotes) || settings.isOn(.editNotes) {
                        MeetingNotesCard(meeting: meeting, match: match, open: show)
                    } else {
                        notes
                    }
                }
                if !turns.isEmpty {
                    if !isSettling { voices(match, isNew).matchAnchor(MatchFocus.anchor("voices")) }
                    transcript(turns, match)
                }
                // Otherwise it is the last line of the transcript.
                if turns.isEmpty, meeting.status.isFinished, let unclear = meeting.unclearLine {
                    Text(unclear).font(.caption).foregroundStyle(Theme.quiet)
                }
                if !isNew {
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
            }
            .padding(20)
            // Longer lines than this are hard to read.
            .frame(maxWidth: isNew ? Theme.pageWidth + 40 : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// One line once every voice is settled. Open by itself while there is a question.
    @ViewBuilder private func voices(_ match: MatchFocus?, _ isNew: Bool) -> some View {
        let asks = !meetings.voicesToChoose(meeting).isEmpty || meeting.details.suggestions?.isEmpty == false
            || meetings.earlierOffer?.meetingID == meeting.id || match?.lines.contains("voices") == true
        if !isNew || asks {
            VoicesCard(meeting: meeting)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                FoldRow("Speakers", detail: voiceNames, isOpen: $showsVoices)
                if showsVoices { VoicesCard(meeting: meeting) }
            }
        }
    }

    private var voiceNames: String {
        var names: [String] = []
        for line in meeting.marked(segments).spoken where !line.speaker.hasSuffix(MeetingSegment.maybe) {
            let name = meeting.name(for: line.speaker)
            if !names.contains(name) { names.append(name) }
        }
        return names.joined(separator: ", ")
    }

    /// "Mon, Dec 28, 6:21 PM, 29 min".
    private var metaLine: String {
        let day = meeting.createdAt.formatted(.dateTime.weekday(.abbreviated))
        var parts = [day, shortDate(meeting.createdAt), meeting.createdAt.formatted(.dateTime.hour().minute())]
        if meeting.duration > 0 { parts.append(formatLength(meeting.duration)) }
        if meeting.micFile != nil { parts.append("recording kept") }
        if meeting.recovered { parts.append("recovered") }
        return parts.joined(separator: ", ")
    }

    /// As the page of 3.0 says it.
    private var oldMetaLine: String {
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
                VStack(alignment: .leading, spacing: 12) {
                    BlockTitle("Notes", caption: MeetingsView.notesOrigin(meeting, isDraft: meetings.isDraft(meeting.id))) {
                        Button("Write Again") { meetings.writeAgain(meeting.id) }
                            .fixedSize()
                            .disabled(busy || models.polish != .ready)
                            .help("Writes the notes again, for example after naming the speakers")
                        CopyButton(what: "notes") { MeetingsView.plainNotes(text) }
                    }
                    if !busy, let warning = MeetingsView.notesWarning(meeting, problem: meetings.notesProblem[meeting.id], isWaiting: meetings.isDraft(meeting.id)) {
                        WarningLabel(warning).font(.caption)
                    }
                    NotesText(notes: text, match: match)
                }
            }
        } else if !busy {
            let problem = meetings.notesProblem[meeting.id]
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    // No greyed button: without the model the way on is its setting.
                    BlockTitle("Notes", caption: problem != nil ? nil : models.polish == .ready ? "Summary, decisions and tasks." : "Notes need the cleanup model.") {
                        if models.polish == .ready {
                            Button("Write Notes") { meetings.writeAgain(meeting.id) }.fixedSize()
                        } else {
                            Button("Open Settings") { navigation.open("settings:model") }.fixedSize()
                        }
                    }
                    if let problem { WarningLabel(problem).font(.caption) }
                }
            }
        }
    }

    // MARK: Transcript

    @ViewBuilder private var exports: some View {
        TitledCopyButton(what: "meeting for an AI assistant", title: "Copy for AI") {
            meetings.markdown(meeting.id) ?? ""
        }
        .fixedSize()
        .help("Copies the notes and the full named transcript as Markdown, ready to paste into an assistant")
        Button("Save as Markdown…") { saveMarkdown() }.fixedSize()
    }

    private var delete: some View {
        Button("Delete", role: .destructive) { confirmDelete = true }.fixedSize()
    }

    private func transcript(_ turns: [Meeting.Turn], _ match: MatchFocus?) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                BlockTitle("Transcript", caption: meetings.canCorrect(meeting) && !isSettling ? "Click a name to change the speaker." : nil) {
                    if !isSettling { UndoCorrection(meeting: meeting) }
                    // The first text of the page says Copy in words, the one below it with the icon.
                    CopyButton(what: "transcript", showsWord: meeting.details.notes == nil) { meeting.transcript(segments, timestamps: true) }
                }
                let marks = Meeting.marked(store.side(meeting.id).marks, in: turns.flatMap(\.lines))
                if !marks.isEmpty {
                    Button { show(turns.flatMap(\.lines).map(\.id).filter(marks.contains)) } label: {
                        Label("\(counted(marks.count, "marked line"))", systemImage: "bookmark.fill")
                    }
                    .buttonStyle(.wordLink)
                    .help("Goes to what you marked in the captions")
                }
                TranscriptLines(meeting: meetings.shown(meeting).meeting, turns: turns, match: match, editable: meetings.canCorrect(meeting), live: isSettling,
                    dictated: meetings.dictated(meeting), bringBack: { meetings.bringBack(meeting.id, $0) },
                    marked: marks, unmark: { lines in unmark(lines, among: turns.flatMap(\.lines)) })
                if meeting.status.isFinished, let unclear = meeting.unclearLine {
                    Text(unclear).font(.caption).foregroundStyle(Theme.quiet)
                }
            }
        }
    }

    private func unmark(_ lines: [String], among all: [MeetingSegment]) {
        store.updateSide(meeting.id) { side in
            let left = (side.marks ?? []).filter { Meeting.marked([$0], in: all).isDisjoint(with: lines) }
            side.marks = left.isEmpty ? nil : left
        }
    }
}

extension MeetingsView {
    /// Notes that are there, but not up to date.
    static func notesWarning(_ meeting: Meeting, problem: String?, isWaiting: Bool = false) -> String? {
        if let problem { return "\(problem) Showing the earlier notes." }
        guard meeting.details.notesStale == true else { return nil }
        return isWaiting ? "Out of date. They are written again as soon as there is room." : "Out of date. They update when the cleanup model is ready."
    }

    /// Who wrote the notes, and that better ones follow. Nil when nobody but the owner did.
    static func notesOrigin(_ meeting: Meeting, isDraft: Bool) -> String? {
        let writer = meeting.details.notesModel.map { "Written by \(NotesModel.writer($0))." }
        return isDraft && meeting.details.notes != nil ? "Draft, better notes follow." + (writer.map { " " + $0 } ?? "") : writer
    }

    /// What is wrong with a meeting, also for one that was saved with the longer sentence of 4.0.
    static func plain(_ problem: String) -> String {
        problem
            .replacingOccurrences(of: " still could not be transcribed. Its recording is kept so you can try again.", with: " is still not transcribed.")
            .replacingOccurrences(of: " could not be transcribed. Its recording is kept so you can try again.", with: " was not transcribed.")
            .replacingOccurrences(of: " could not be transcribed, and its recording is no longer there.", with: " was not transcribed, and its recording is gone.")
            .replacingOccurrences(of: " could not be transcribed, and its recording is no longer kept.", with: " was not transcribed, and its recording is gone.")
    }

    /// Notes for the clipboard: headings on their own line, bullets as dashes.
    /// Tasks that are only a maybe stand under a heading of their own, as on the page.
    static func plainNotes(_ notes: String, isMaybe: (String) -> Bool = { _ in false }) -> String {
        var out: [String] = []
        let (sure, maybe) = MeetingNotes.apart(notes, Set(TodoFinder.taskRows(notes).filter(isMaybe)))
        let lines = MeetingNotes.lines(sure) + (maybe.isEmpty ? [] : [.heading("Maybe")] + maybe.flatMap(MeetingNotes.lines))
        for line in lines {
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
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(MeetingNotes.lines(notes).enumerated()), id: \.offset) { index, line in
                let shown = match?.highlighted(line.text, line: "note:\(index)") ?? AttributedString(line.text)
                Group {
                    switch line {
                    case .heading:
                        // A heading that a search found keeps its saved words, so the match shows.
                        Text(match?.lines.contains("note:\(index)") == true ? shown : AttributedString(MeetingKind.shown(line.text)))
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
    /// The calendar meeting the fields were filled in from.
    @State private var invitation: CalendarMeeting?

    /// People in the Directory, the ones with a known voice first.
    private var known: [VocabularyTerm] {
        let chosen = Set(Meeting.parsePeople(people).map(VocabularyText.key))
        return store.terms.filter { $0.kind == .person && $0.enabled && !chosen.contains($0.key) }
            .sorted { (($0.knowsVoice ? 0 : 1), $0.text.lowercased()) < (($1.knowsVoice ? 0 : 1), $1.text.lowercased()) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New meeting").font(.title2.weight(.semibold))
            Form {
                TextField("Title", text: $title, prompt: Text("Optional"))
                TextField("With", text: $people, prompt: Text("Names, separated by commas"))
            }
            .formStyle(.grouped)
            if !known.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(known.prefix(12)) { person in
                            Button {
                                people = (Meeting.parsePeople(people) + [person.text]).joined(separator: ", ")
                            } label: {
                                Label(person.text, systemImage: person.knowsVoice ? "waveform" : "person")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(person.knowsVoice ? "Add, voice known" : "Add")
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Start Recording") {
                    meetings.start(title: title, people: people)
                    if let invitation, title == invitation.title, let id = meetings.activeID { meetings.setInvitation(id, invitation) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            // A calendar meeting happening now fills in the fields.
            // So does the one Home named as next, when the sheet was opened from there.
            let navigation = DashboardWindow.shared.navigation
            let planned = navigation.plannedMeeting
            navigation.plannedMeeting = nil
            guard title.isEmpty, people.isEmpty, let now = planned ?? AppModel.shared.watcher.currentCalendarMeeting() else { return }
            invitation = now
            title = now.title
            people = now.people.joined(separator: ", ")
        }
    }
}

/// The page of 3.0 names what it copies on the button.
private struct TitledCopyButton: View {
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
