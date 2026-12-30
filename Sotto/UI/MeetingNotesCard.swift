import SwiftUI

/// The notes of a finished meeting, line by line: a click opens what was said,
/// tasks can be ticked, lines can be changed, and nothing is cut off.
struct MeetingNotesCard: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var meetings: MeetingController
    @EnvironmentObject private var models: ModelStatus
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var todos: TodoList
    let meeting: Meeting
    var match: MatchFocus?
    /// Opens the transcript at these lines.
    let open: ([String]) -> Void

    @State private var unfolded = Set<String>()
    @State private var editing: String?
    /// Where the line being edited stands, and what it said: the notes may be written again meanwhile.
    @State private var editingIn = ""
    @State private var editingFrom = ""
    @State private var adding: String?
    @State private var draft = ""
    @State private var showsDoubtful = false

    private var isBusy: Bool { meetings.working[meeting.id] != nil }
    private var canEdit: Bool { settings.isOn(.editNotes) }

    /// One line on the page, with the number search knows it by.
    private struct Row: Identifiable {
        var index: Int
        var line: NoteLine
        var id: String { line.id }
    }

    private struct Block: Identifiable {
        var title: String
        /// The number of its heading.
        var index: Int
        var rows: [Row]
        var id: Int { index }
    }

    /// Counted the way `MeetingNotes.lines` counts the saved text, headings included.
    private func blocks(_ lines: [NoteLine], _ length: NotesLength) -> [Block] {
        var blocks: [Block] = []
        var index = 0
        for line in lines where line.isShown && (length == .more || line.section != MeetingKind.points || line.isUsers) {
            if blocks.last?.title != line.section {
                blocks.append(Block(title: line.section, index: index, rows: []))
                index += 1
            }
            blocks[blocks.count - 1].rows.append(Row(index: index, line: line))
            index += 1
        }
        return blocks
    }

    var body: some View {
        let side = store.side(meeting.id)
        let lines = meetings.noteLines(meeting)
        let length = side.length ?? .usual
        let kind = side.kind ?? .general
        let blocks = blocks(lines, length)
        let maybes = blocks.filter { $0.title == MeetingKind.tasks }.flatMap(\.rows).filter(isMaybe)
        Card {
            VStack(alignment: .leading, spacing: 12) {
                header(lines)
                if !isBusy, let warning = MeetingsView.notesWarning(meeting, problem: meetings.notesProblem[meeting.id], isWaiting: isDraft) {
                    WarningLabel(warning).font(.caption)
                }
                if !isBusy, let offer = meetings.offer(for: meeting) { NotesOfferLine(offer: offer, meetingID: meeting.id) }
                ForEach(side.unread ?? [], id: \.self) { spot in
                    WarningLabel("Not in these notes: \(formatClock(spot.start)) to \(formatClock(spot.end)).").font(.callout)
                }
                ForEach(blocks.filter { shows($0) }) { block in section(block, kind, length) }
                if let editing, !lines.contains(where: { isEditing($0) && $0.isShown }) { orphan(editing) }
                if !side.unsure.isEmpty || !maybes.isEmpty { doubtful(maybes, side.unsure) }
                if side.lines != nil, side.lines?.contains(where: { $0.state == .written }) == true { lengths(length) }
            }
        }
        // It knows which tasks are certain.
        .onAppear { todos.start() }
    }

    // MARK: Header

    private func header(_ lines: [NoteLine]) -> some View {
        // The caption has a line of its own: beside three controls it would be a few letters wide.
        VStack(alignment: .leading, spacing: 2) {
            BlockTitle("Notes") {
                if settings.isOn(.checkedNotes), settings.isOn(.meetingKinds) {
                    Picker("Kind of meeting", selection: Binding(get: { meetings.notesKind(meeting) }, set: { meetings.setKind(meeting.id, $0) })) {
                        ForEach(MeetingKind.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(isBusy || models.polish != .ready)
                    .help("Each kind of meeting has its own sections. Remembered for meetings with the same title.")
                }
                CopyButton(what: "notes") {
                    MeetingsView.plainNotes(meeting.details.notes ?? "") { row in lines.contains { $0.section == MeetingKind.tasks && $0.text == row && isMaybe($0) } }
                }
                MoreMenu("these notes") {
                    Section {
                        Button("Write Again") { meetings.writeAgain(meeting.id) }.disabled(isBusy || models.polish != .ready)
                        if canEdit {
                            Menu("Add a Line") {
                                ForEach([MeetingKind.decisions, MeetingKind.tasks, MeetingKind.open, MeetingKind.own], id: \.self) { title in
                                    Button(MeetingKind.shown(title)) { adding = title; draft = "" }
                                }
                            }
                            if lines.contains(where: { $0.state == .hidden }) { Button("Bring Back Removed Lines") { meetings.showHiddenNotes(meeting.id) } }
                        }
                    }
                }
            }
            if let caption { Text(caption).font(.caption).foregroundStyle(Theme.quiet) }
        }
    }

    private var hasSources: Bool { store.side(meeting.id).lines?.contains { !$0.sources.isEmpty } == true }

    private var isDraft: Bool { meetings.isDraft(meeting.id) }

    private var caption: String? {
        let parts = [MeetingsView.notesOrigin(meeting, isDraft: isDraft), hasSources ? "Click a line to see what was said." : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The same test as on Home. One that is ticked off is nobody's question any more.
    private func isMaybe(_ line: NoteLine) -> Bool {
        !line.isUsers && todos.isMaybe(line.text, in: meeting.id) && meetings.tick(meeting.id, line.text) == nil
    }
    /// One that is being changed stays where it is.
    private func isMaybe(_ row: Row) -> Bool { editing != row.id && isMaybe(row.line) }

    /// A heading with nothing but maybes under it has nothing to show, unless a line is being added there.
    private func shows(_ block: Block) -> Bool { block.title != MeetingKind.tasks || adding == block.title || !block.rows.allSatisfy(isMaybe) }

    // MARK: Lines

    @ViewBuilder private func section(_ all: Block, _ kind: MeetingKind, _ length: NotesLength) -> some View {
        let block = all.title == MeetingKind.tasks ? Block(title: all.title, index: all.index, rows: all.rows.filter { !isMaybe($0) }) : all
        let folded = folded(block, kind, length)
        let isOpen = unfolded.contains(block.title) || editing.map(folded.contains) == true || block.rows.contains { folded.contains($0.id) && match?.lines.contains("note:\($0.index)") == true }
        VStack(alignment: .leading, spacing: 4) {
            // A heading that a search found keeps its saved words, so the match shows.
            Text(match.flatMap { $0.lines.contains("note:\(block.index)") ? $0.highlighted(block.title, line: "note:\(block.index)") : nil } ?? AttributedString(MeetingKind.shown(block.title)))
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .matchAnchor(MatchFocus.anchor("note:\(block.index)"))
            ForEach(block.rows.filter { isOpen || !folded.contains($0.id) }) { row in
                if isEditing(row.line) { editor(row.line) } else { line(row, in: block.title) }
            }
            if !folded.isEmpty, !isOpen {
                Button("Show \(folded.count) more") { unfolded.insert(block.title) }
                    .buttonStyle(.wordLink)
                    .font(.callout)
            } else if !folded.isEmpty {
                Button("Show less") { unfolded.remove(block.title) }.buttonStyle(.wordLink).font(.callout)
            }
            if adding == block.title { newLine(block.title) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if block.id == lastBlock, let adding, !titles.contains(adding) {
            VStack(alignment: .leading, spacing: 4) {
                Text(MeetingKind.shown(adding)).font(.subheadline.weight(.semibold))
                newLine(adding)
            }
        }
    }

    private var titles: Set<String> { Set(blocks(meetings.noteLines(meeting), store.side(meeting.id).length ?? .usual).filter { shows($0) }.map(\.title)) }
    private var lastBlock: Int? { blocks(meetings.noteLines(meeting), store.side(meeting.id).length ?? .usual).last { shows($0) }?.id }

    /// Under the fold: less important, or more than the chosen length shows. The user's own lines never.
    private func folded(_ block: Block, _ kind: MeetingKind, _ length: NotesLength) -> Set<String> {
        guard length != .more else { return [] }
        let limit = kind.limit(block.title, length)
        var shown = 0
        var folded = Set<String>()
        for row in block.rows where !row.line.isUsers {
            if row.line.isMinor == true || shown >= limit { folded.insert(row.id) } else { shown += 1 }
        }
        return folded
    }

    private func line(_ row: Row, in title: String) -> some View {
        let line = row.line
        let isTask = title == MeetingKind.tasks && canEdit && meetings.task(line.text) != nil
        let isDone = isTask && meetings.tick(meeting.id, line.text) != nil
        return NoteRow(
            text: match?.highlighted(line.text, line: "note:\(row.index)") ?? AttributedString(line.text), plain: line.text, line: line,
            mark: title == MeetingKind.summary ? .none : isTask ? .box(isDone) : .dot, quote: quote(line),
            canEdit: canEdit,
            tick: { meetings.setTick(meeting.id, line.text, $0) },
            open: { open(line.sources) },
            edit: { (draft, editingFrom, editingIn) = (line.text, line.text, title); editing = line.id },
            remove: { meetings.hideNote(meeting.id, line.id) }
        )
        .matchAnchor(MatchFocus.anchor("note:\(row.index)"))
    }

    /// What was said, for a line that rests on something.
    private func quote(_ line: NoteLine) -> String? {
        guard !line.sources.isEmpty else { return nil }
        let wanted = Set(line.sources)
        let said = meeting.marked(store.segments(of: meeting.id)).spoken.filter { wanted.contains($0.id) }
        guard !said.isEmpty else { return nil }
        return Meeting.turns(said).prefix(5).map { "\(meeting.name(for: $0.speaker)), \(formatClock($0.start)): \u{201C}\($0.text)\u{201D}" }.joined(separator: "\n")
    }

    private func isEditing(_ line: NoteLine) -> Bool { editing.map { MeetingController.isSame(line, $0, editingFrom) } == true }

    private func editor(_ line: NoteLine) -> some View {
        NoteField(text: $draft, prompt: "Leave empty to remove the line") {
            editing = nil
            meetings.editNote(meeting.id, line.id, draft, in: editingIn, was: editingFrom)
        } cancel: { editing = nil }
    }

    /// The notes were written again while a line was being typed: what was typed so far stays in its field.
    private func orphan(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(MeetingKind.shown(editingIn)).font(.subheadline.weight(.semibold))
            NoteField(text: $draft, prompt: "Add a line") {
                editing = nil
                if draft != editingFrom { meetings.editNote(meeting.id, id, draft, in: editingIn, was: editingFrom) }
            } cancel: { editing = nil }
        }
    }

    private func newLine(_ title: String) -> some View {
        NoteField(text: $draft, prompt: title == MeetingKind.tasks ? "Name: what they will do" : "Add a line") {
            meetings.addNote(meeting.id, title, draft)
            adding = nil
        } cancel: { adding = nil }
    }

    // MARK: Maybe

    /// Folded: they may be right, and nobody counts on them until somebody says so. First the
    /// tasks that nobody was heard to take on, then what the writer was not sure of.
    private func doubtful(_ tasks: [Row], _ unsure: [NoteLine]) -> some View {
        let lines = tasks.map(\.line) + unsure
        let isFound = tasks.contains { match?.lines.contains("note:\($0.index)") == true }
        let isOpen = showsDoubtful || isFound
        return VStack(alignment: .leading, spacing: 8) {
            // Its title stands on the edge of the other headings, the chevron after it.
            Button { showsDoubtful.toggle() } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("Maybe (\(lines.count))").font(.subheadline.weight(.semibold))
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Text(tasks.isEmpty ? "Not in the notes until you keep them." : "Not certain until you keep them.").font(.caption).foregroundStyle(Theme.quiet)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "open" : "folded")
            if isOpen {
                ForEach(lines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(MeetingKind.shown(line.section)).font(.caption).foregroundStyle(Theme.quiet)
                            if let row = tasks.first(where: { $0.id == line.id }) {
                                Text(match?.highlighted(line.text, line: "note:\(row.index)") ?? AttributedString(line.text)).matchAnchor(MatchFocus.anchor("note:\(row.index)"))
                            } else {
                                Text(line.text)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { open(line.sources) }
                        .help(quote(line) ?? "")
                        if let start = line.start {
                            Button(formatClock(start)) { open(line.sources) }
                                .buttonStyle(.wordLink)
                                .font(.caption.monospacedDigit())
                                .accessibilityLabel("Open what was said at \(formatClock(start))")
                        }
                        Button("Keep") { meetings.keepNote(meeting.id, line.id) }.fixedSize()
                        Button("Remove") { meetings.hideNote(meeting.id, line.id) }.fixedSize()
                    }
                }
            }
        }
        .disabled(!canEdit)
    }

    // MARK: Length

    private func lengths(_ length: NotesLength) -> some View {
        HStack(spacing: 12) {
            Button("Shorter") { meetings.setNotesLength(meeting.id, length == .more ? .usual : .shorter) }
                .disabled(length == .shorter)
            Button("More detail") { meetings.setNotesLength(meeting.id, length == .shorter ? .usual : .more) }
                .disabled(length == .more)
        }
        .buttonStyle(.wordLink)
        .font(.callout)
        .padding(.top, 2)
        .help("Remembered for the next meetings. Nothing is lost: what does not show is under \u{201C}Show more\u{201D}.")
    }
}

/// One line, one button, and a way to never see it again.
private struct NotesOfferLine: View {
    @EnvironmentObject private var meetings: MeetingController
    let offer: MeetingController.Offer
    let meetingID: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(offer.words).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
            Button(offer.button) { if offer == .better { meetings.useBetterNotes(meetingID) } else { meetings.writeRecentAgain() } }.fixedSize()
            Button { meetings.dismissOffer() } label: { Label("Not now", systemImage: "xmark").labelStyle(.iconOnly) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Do not ask again")
        }
    }
}

/// One line of the notes. The time at its end opens what was said, and so does the line itself.
private struct NoteRow: View {
    enum Mark: Equatable { case none, dot, box(Bool) }

    let text: AttributedString
    let plain: String
    let line: NoteLine
    let mark: Mark
    let quote: String?
    let canEdit: Bool
    let tick: (Bool) -> Void
    let open: () -> Void
    let edit: () -> Void
    let remove: () -> Void
    @State private var isHovered = false

    private var isDone: Bool { mark == .box(true) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            switch mark {
            case .none: EmptyView()
            case .dot: Text("\u{2022}").foregroundStyle(.secondary).accessibilityHidden(true)
            case .box(let isDone):
                Toggle(isOn: Binding(get: { isDone }, set: tick)) { Text(plain) }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .help(isDone ? "Mark as open" : "Mark as done")
            }
            Text(text)
                .strikethrough(isDone)
                .foregroundStyle(isDone ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if quote != nil { open() } }
                .help(quote ?? "")
            if canEdit, isHovered {
                Button(action: edit) { Label("Edit", systemImage: "pencil").labelStyle(.iconOnly) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Edit this line. Your version is kept.")
            }
            if line.state == .own || line.state == .edited {
                Text(line.state == .own ? "my note" : "edited").font(.caption).foregroundStyle(Theme.quiet)
            }
            if quote != nil, let start = line.start {
                Button(formatClock(start), action: open)
                    .buttonStyle(.wordLink)
                    .font(.caption.monospacedDigit())
                    .help(quote ?? "")
                    .accessibilityLabel("Open what was said at \(formatClock(start))")
            }
        }
        .padding(.vertical, 2)
        .onHover { isHovered = $0 }
        .contextMenu {
            if quote != nil { Button("Show What Was Said", action: open) }
            Button("Copy Line") { OutputService.copy(plain) }
            if canEdit {
                Divider()
                Button("Edit\u{2026}", action: edit)
                Button("Remove", action: remove)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Edit") { if canEdit { edit() } }
    }
}

/// A line being typed. Return saves, Escape leaves it as it was.
struct NoteField: View {
    @Binding var text: String
    let prompt: String
    let save: () -> Void
    let cancel: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            TextField(prompt, text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(save)
                .onExitCommand(perform: cancel)
            Button("Cancel", action: cancel).fixedSize()
            Button("Save", action: save).fixedSize()
        }
        .onAppear {
            isFocused = true
            // A field that gets the focus this way has everything selected, and the next key would replace it.
            let typed = text
            Task { @MainActor in
                for _ in 0..<50 where !Self.cursorToEnd(of: typed) { try? await Task.sleep(nanoseconds: 10_000_000) }
            }
        }
    }

    /// False while no field with this text has the focus.
    @discardableResult
    static func cursorToEnd(of text: String) -> Bool {
        for window in NSApp.windows {
            guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, editor.string == text else { continue }
            // Somebody who was quicker than this has put it where they want it.
            if editor.selectedRange().length == text.utf16.count { editor.moveToEndOfDocument(nil) }
            return true
        }
        return false
    }
}

// MARK: During the meeting

/// A plain field for the user's own words. Saved while typing.
struct OwnNotesField: View {
    @EnvironmentObject private var meetings: MeetingController
    let meetingID: String
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("My notes").font(.headline).accessibilityAddTraits(.isHeader)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel("My notes")
                if text.isEmpty {
                    Text("One point per line. Your lines stay as typed.")
                        .foregroundStyle(Theme.quiet)
                        // Where the editor puts its first letter.
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(8)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous))
        }
        .padding(20)
        .onAppear { text = meetings.ownNotes(meetingID) }
        .onChange(of: text) { _, new in if new != meetings.ownNotes(meetingID) { meetings.typeOwnNotes(meetingID, new) } }
        .onDisappear { meetings.saveOwnNotes() }
    }
}

/// What the last ten minutes were about, above the live transcript.
struct CatchUpCard: View {
    @EnvironmentObject private var meetings: MeetingController
    let catchUp: MeetingController.CatchUp
    /// The transcript lines on screen, to say who a point came from.
    let quote: (NoteLine) -> String?

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("\(formatClock(catchUp.from)) to \(formatClock(catchUp.to))").font(.headline)
                    Spacer(minLength: 12)
                    Button { meetings.closeCatchUp() } label: { Label("Close", systemImage: "xmark").labelStyle(.iconOnly) }
                        .buttonStyle(.borderless)
                        .help("Close")
                }
                switch catchUp.state {
                case .reading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading the last ten minutes").foregroundStyle(Theme.quiet)
                    }
                case .nothing: Text("Nothing to note yet.").foregroundStyle(Theme.quiet)
                case .failed(let problem): WarningLabel(problem)
                case .ready:
                    // Only as tall as it has to be.
                    Group {
                        if catchUp.rows.count <= 6 { points } else { ScrollView { points }.frame(height: 220) }
                    }
                    .textSelection(.enabled)
                }
            }
        }
    }

    private var points: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(catchUp.rows.enumerated()), id: \.element.id) { index, row in
                if index == 0 || catchUp.rows[index - 1].section != row.section, row.section != MeetingKind.summary {
                    Text(MeetingKind.shown(row.section)).font(.subheadline.weight(.semibold)).padding(.top, index == 0 ? 0 : 4)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if row.section != MeetingKind.summary { Text("\u{2022}").foregroundStyle(.secondary) }
                    Text(row.text).frame(maxWidth: .infinity, alignment: .leading)
                    if let start = row.start { Text(formatClock(start)).font(.caption.monospacedDigit()).foregroundStyle(Theme.quiet) }
                }
                .help(quote(row) ?? "")
            }
        }
    }
}

/// Stands in the transcript where a dictation was left out.
struct DictatedNote: View {
    let lines: [MeetingSegment]
    let bringBack: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.badge.xmark").accessibilityHidden(true)
            Text("You dictated here.")
            Button("Show in Meeting", action: bringBack)
                .buttonStyle(.wordLink)
                .help("Puts it back into the transcript, search and the next notes")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.leading, 56)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: The live transcript

/// Follows the newest line while the end is in sight, and stays put once the
/// reader scrolls up.
struct FollowingScroll<Content: View>: View {
    /// Changes when a line is added or grows.
    let newest: Meeting.Turn?
    let staysPut: Bool
    @ViewBuilder var content: Content

    @State private var isFollowing = true
    @State private var place = Place()

    private struct Place: Equatable {
        var bottom: CGFloat = 0
        var height: CGFloat = 0
    }

    private struct PlaceKey: PreferenceKey {
        static var defaultValue: Place { Place() }
        static func reduce(value: inout Place, nextValue: () -> Place) { value = nextValue() }
    }

    var body: some View {
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        content
                        Color.clear.frame(height: 1).id("end")
                    }
                    .background(GeometryReader { inner in
                        let frame = inner.frame(in: .named("live"))
                        Color.clear.preference(key: PlaceKey.self, value: Place(bottom: frame.maxY, height: frame.height))
                    })
                }
                .coordinateSpace(name: "live")
                .onPreferenceChange(PlaceKey.self) { new in
                    let distance = new.bottom - outer.size.height
                    // Longer without having been scrolled: a new line, not the reader.
                    if distance <= 24 { isFollowing = true } else if abs(new.height - place.height) < 0.5, new.bottom > place.bottom + 1 { isFollowing = false }
                    place = new
                }
                .onChange(of: newest) { _, _ in if isFollowing || !staysPut { proxy.scrollTo("end", anchor: .bottom) } }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                .overlay(alignment: .bottom) {
                    if staysPut, !isFollowing {
                        Button {
                            isFollowing = true
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) }
                        } label: {
                            Label("New Lines", systemImage: "arrow.down")
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.end, modifiers: [])
                        .padding(.bottom, 12)
                        .help("Goes to the newest line and follows again (End)")
                    }
                }
            }
        }
    }
}
