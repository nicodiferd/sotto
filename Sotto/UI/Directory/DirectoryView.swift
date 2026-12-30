import AppKit
import SwiftUI

/// The Directory of 4.0: words, snippets and what Sotto knows about the
/// owner. With the switch off, `DictionaryView` is shown as in 3.0.
struct DirectoryView: View {
    enum Page: String, CaseIterable, Identifiable {
        case words, snippets, about
        var id: String { rawValue }
        var title: String {
            switch self {
            case .words: return "Words"
            case .snippets: return "Snippets"
            case .about: return "About Me"
            }
        }
    }

    @EnvironmentObject private var settings: AppSettings
    @State var page = Page.words

    private var pages: [Page] {
        [.words] + (settings.isOn(.snippets) ? [.snippets] : []) + (settings.isOn(.aboutMe) ? [.about] : [])
    }

    var body: some View {
        Group {
            switch pages.contains(page) ? page : .words {
            case .words: WordsPage()
            case .snippets: SnippetsPage()
            case .about: AboutMePage()
            }
        }
        .navigationTitle("Directory")
        .toolbar {
            if pages.count > 1 {
                ToolbarItem(placement: .principal) {
                    Picker("Page", selection: $page) { ForEach(pages) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented)
                }
            }
        }
    }
}

enum Directory {
    /// Captions outside a list row. The system's secondary is under 4.5 to 1 on white.
    static let quiet = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.76, alpha: 1) : NSColor(white: 0.35, alpha: 1)
    })
}

struct WordsPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var personal: PersonalStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus
    @EnvironmentObject private var navigation: DashboardNavigation

    @State private var query = ""
    @State var draft = ""
    @State private var draftAliases = ""
    /// nil until the owner picks one.
    @State private var draftKind: VocabularyTerm.Kind?
    @State private var filter: VocabularyTerm.Kind?
    @State private var selection = Set<String>()
    @State private var order = [KeyPathComparator(\Row.name, comparator: .localizedStandard)]
    @State private var editing: VocabularyTerm?
    @State private var sheet: Sheet?
    @FocusState private var isAdding: Bool

    enum Sheet: String, Identifiable {
        case learn, mail, survey, proposals
        var id: String { rawValue }
    }

    struct Row: Identifiable {
        let term: VocabularyTerm
        let state: Listening.State
        let lastUsed: Date?
        var id: String { term.id }
        var name: String { term.text }
        var kind: String { term.kind.title }
        var aliases: String { term.aliases.joined(separator: ", ") }
        var from: String { term.pack.isEmpty ? term.source.title : term.pack }
        var used: Date { lastUsed ?? .distantPast }
        var place: Int {
            switch state {
            case .listening: return 0
            case .waiting: return 1
            case .stopped: return 2
            case .off: return 3
            }
        }
    }

    private var rows: [Row] {
        let states = model.listeningPlan().states
        let needle = query.trimmingCharacters(in: .whitespaces)
        return store.terms.filter { term in
            (filter == nil || term.kind == filter)
                && (needle.isEmpty || ([term.text, term.note, term.pack] + term.aliases + (term.formerNames ?? [])).contains { $0.localizedCaseInsensitiveContains(needle) })
        }
        .map { Row(term: $0, state: states[$0.id] ?? .off, lastUsed: personal.uses[$0.id]?.last) }
        .sorted(using: order)
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            header
            if store.terms.isEmpty {
                empty
            } else if rows.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "Nothing here" : "No matches", systemImage: "magnifyingglass",
                    description: Text(query.isEmpty ? "No word in your Directory is of this kind." : "No word has \u{201C}\(query)\u{201D}."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                table(rows)
            }
            Divider()
            footer
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search words")
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Find My Words\u{2026}") { sheet = .learn }
                    if settings.isOn(.mailLearning) { Button("Learn from My Sent Mail\u{2026}") { sheet = .mail } }
                    Button("Add My Apps\u{2026}") { sheet = .survey }
                    Divider()
                    Button("Your Page") { navigation.openPerson(named: SearchItem.me) }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .help("More")
            }
        }
        .sheet(item: $editing) { TermEditor(term: $0) }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .learn: LearnSheet()
            case .mail: MailSheet()
            case .survey: SurveySheet()
            case .proposals: ProposalsSheet()
            }
        }
        .background { shortcuts }
    }

    // MARK: Adding

    /// The entry with this spelling. Typing it again adds a misheard form and never changes what it is.
    private var known: VocabularyTerm? { store.terms.first { $0.key == VocabularyText.key(draft) && !$0.key.isEmpty } }
    private var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespaces).isEmpty }

    private var header: some View {
        PaneBar {
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                HStack(spacing: Theme.Space.s8) {
                    TextField("Add a word or name", text: $draft)
                        .frame(minWidth: 160, maxWidth: 280)
                        .focused($isAdding)
                        .onSubmit(add)
                    if hasDraft {
                        TextField(known == nil ? "Misheard as, optional" : "Misheard as", text: $draftAliases)
                            .frame(minWidth: 140, maxWidth: 260)
                            .onSubmit(add)
                        if known == nil {
                            Picker("Kind", selection: Binding(get: { draftKind ?? guess }, set: { draftKind = $0 })) {
                                ForEach(VocabularyTerm.Kind.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        Button(known == nil ? "Add" : "Add Spelling", action: add)
                            .fixedSize()
                            .help(known.map { "Adds this spelling to \($0.text)" } ?? "")
                            .disabled(known != nil && splitAliases(draftAliases).isEmpty && known?.text == draft.trimmingCharacters(in: .whitespaces))
                    }
                    Spacer(minLength: 0)
                    Picker("Show", selection: $filter) {
                        Text("All kinds").tag(VocabularyTerm.Kind?.none)
                        Divider()
                        ForEach([VocabularyTerm.Kind.person, .company, .software, .term]) { Text($0.plural).tag(VocabularyTerm.Kind?.some($0)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .textFieldStyle(.roundedBorder)
                if let line = Self.suggestionsLine(new: personal.proposals.filter { $0.addedID == nil }.count + store.waitingFixes.count, added: personal.proposals.filter { $0.addedID != nil }.count) {
                    HStack(spacing: Theme.Space.s8) {
                        Text(line)
                        Button("Review\u{2026}") { sheet = .proposals }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    /// "8 suggestions", "8 suggestions, 1 added", "1 word added". Nil with nothing to review.
    static func suggestionsLine(new: Int, added: Int) -> String? {
        if new > 0 { return counted(new, "suggestion") + (added > 0 ? ", \(added) added" : "") }
        return added > 0 ? "\(counted(added, "word")) added" : nil
    }

    /// Somebody from a meeting is a person, an app on the survey list is software.
    private var guess: VocabularyTerm.Kind {
        let key = VocabularyText.key(draft)
        guard key.count >= 2 else { return .term }
        let people = store.meetings.contains { ($0.details.people + Array($0.details.speakerNames.values)).contains { VocabularyText.key($0) == key } }
        return people ? .person : .term
    }

    private func add() {
        guard let term = Self.adding(draft, aliases: draftAliases, kind: draftKind ?? guess, to: store.terms) else { return }
        store.saveTerms([term])
        selection = [term.id]
        (draft, draftAliases, draftKind) = ("", "", nil)
        isAdding = true
    }

    /// A known entry keeps its kind, its note, its voice and whether it is on.
    static func adding(_ typed: String, aliases: String, kind: VocabularyTerm.Kind, to terms: [VocabularyTerm]) -> VocabularyTerm? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !VocabularyText.key(text).isEmpty else { return nil }
        if var known = terms.first(where: { $0.key == VocabularyText.key(text) }) {
            known.text = text
            known.aliases = mergeAliases(known.aliases, splitAliases(aliases), excluding: text)
            known.fixCase = !English.isEveryday(text)
            return known
        }
        return VocabularyTerm(
            text: text, aliases: mergeAliases([], splitAliases(aliases), excluding: text), source: .manual, fixCase: !English.isEveryday(text), kind: kind)
    }

    // MARK: The list

    private func table(_ rows: [Row]) -> some View {
        Table(rows, selection: $selection, sortOrder: $order) {
            TableColumn("Word", value: \.name) { row in
                HStack(spacing: Theme.Space.s4) {
                    Text(row.term.text)
                        .foregroundStyle(row.term.enabled ? .primary : .secondary)
                        .help(row.term.text)
                    if row.term.kind == .person {
                        Button { navigation.openPerson(named: row.term.text) } label: {
                            Label("Open \(row.term.text)\u{2019}s Page", systemImage: "chevron.right").font(.caption.weight(.semibold))
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Meetings, quotes and tasks of \(row.term.text) (\u{2318}I)")
                    }
                    if row.term.isPinned {
                        Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary)
                            .help("Always listened for").accessibilityLabel("Always listened for")
                    }
                    if row.term.knowsVoice {
                        Image(systemName: "waveform").font(.caption).foregroundStyle(.secondary)
                            .help("Sotto knows this voice").accessibilityLabel("Sotto knows this voice")
                    }
                }
            }
            .width(min: 120, ideal: 180)
            TableColumn("Kind", value: \.kind) { row in Text(row.kind).foregroundStyle(.secondary).help([row.term.note, row.from].filter { !$0.isEmpty }.joined(separator: ". ")) }
                .width(min: 56, ideal: 70, max: 110)
            TableColumn("Misheard as", value: \.aliases) { row in Text(row.aliases).foregroundStyle(.secondary).help(row.aliases) }
                .width(min: 80, ideal: 130)
            TableColumn("Last said", value: \.used) { row in
                Text(row.lastUsed.map(Self.day) ?? "").foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 62, ideal: 72, max: 110)
            TableColumn("Status", value: \.place) { row in state(row) }
                .width(min: 74, ideal: 84, max: 120)
        }
        // Ten words do not need a ladder of empty bars under them.
        .alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: String.self) { menu($0) } primaryAction: { ids in
            if ids.count == 1, let id = ids.first { editing = store.terms.first { $0.id == id } }
        }
        .onDeleteCommand { delete(selection) }
    }

    static func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        let isThisYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        return date.formatted(isThisYear ? .dateTime.day().month(.abbreviated) : .dateTime.month(.abbreviated).year())
    }

    /// Nothing for a word that is listened for: only what is different is said.
    @ViewBuilder private func state(_ row: Row) -> some View {
        switch settings.vocabularyBoost ? row.state : row.state == .off ? .off : .waiting {
        case .listening: Text("").accessibilityLabel("Listening")
        case .waiting:
            Text("Waiting").foregroundStyle(.secondary)
                .help(settings.vocabularyBoost
                    ? "Words you say more often come first. It is still spelled right. Right-click to listen for it every time."
                    : "Listening is off in Settings")
        case .stopped:
            Text("Stopped")
                .help("You changed it back twice. Right-click to listen again.")
        case .off: Text("Off").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func menu(_ ids: Set<String>) -> some View {
        let chosen = store.terms.filter { ids.contains($0.id) }
        if chosen.isEmpty {
            EmptyView()
        } else {
            if chosen.count == 1, let one = chosen.first {
                if one.kind == .person { Button("Open Page") { navigation.openPerson(named: one.text) } }
                Button("Edit\u{2026}") { editing = one }
            } else {
                Menu("Join \(chosen.count) Words as") {
                    ForEach(chosen) { term in Button(term.text) { join(ids, into: term.id) } }
                }
            }
            Divider()
            if chosen.contains(where: { personal.uses[$0.id]?.stopped == true }) {
                Button("Listen Again") { chosen.forEach { personal.startAgain($0.id) }; listen() }
            }
            if chosen.contains(where: { !$0.isPinned }) {
                Button("Always Listen") { change(chosen) { $0.pinned = true; $0.enabled = true } }
            } else {
                Button("Listen When There Is Room") { change(chosen) { $0.pinned = nil } }
            }
            if chosen.contains(where: { !$0.enabled }) {
                Button("Turn On") { change(chosen) { $0.enabled = true } }
            } else {
                Button("Turn Off") { change(chosen) { $0.enabled = false } }
            }
            Menu("Set Kind") {
                ForEach(VocabularyTerm.Kind.allCases) { kind in Button(kind.title) { change(chosen) { $0.kind = kind } } }
            }
            Divider()
            if chosen.contains(where: \.knowsVoice) {
                Button("Forget Voice") { store.forgetVoices(of: ids) }.help(BackupService.voiceStays)
            }
            Button(chosen.count > 1 ? "Delete \(chosen.count) Words" : "Delete", role: .destructive) { delete(ids) }
        }
    }

    private func change(_ terms: [VocabularyTerm], _ change: (inout VocabularyTerm) -> Void) {
        store.saveTerms(terms.map { term in
            var term = term
            change(&term)
            return term
        })
    }

    private func listen() { Task { await model.syncVocabulary() } }

    private func delete(_ ids: Set<String>) {
        store.removeTerms(ids)
        selection.subtract(ids)
    }

    private func join(_ ids: Set<String>, into id: String) {
        store.joinTerms(ids, into: id)
        selection = [id]
    }

    private var shortcuts: some View {
        Group {
            Button("Open Page") {
                if selection.count == 1, let one = store.terms.first(where: { selection.contains($0.id) && $0.kind == .person }) { navigation.openPerson(named: one.text) }
            }
            .keyboardShortcut("i", modifiers: .command)
            if !store.removed.isEmpty {
                Button("Undo") { store.undoRemoving() }.keyboardShortcut("z", modifiers: .command)
            }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: Below and empty

    @ViewBuilder private var footer: some View {
        HStack(spacing: Theme.Space.s8) {
            if !store.removed.isEmpty {
                Text(store.removed.message).lineLimit(1).truncationMode(.middle)
                Button("Undo") { store.undoRemoving() }
            } else if let stopped = personal.justStopped {
                Text("Stopped listening for \u{201C}\(stopped.text)\u{201D}: you changed it back twice.").lineLimit(1).truncationMode(.middle)
                Button("Listen Again") { personal.startAgain(stopped.id); listen() }
            } else {
                Text(counted(store.terms.count, "word")).foregroundStyle(Theme.quiet)
                DirectoryListeningStatus()
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, Theme.Space.s20)
        .padding(.vertical, Theme.Space.s8)
        .frame(minHeight: 38)
        .background(.bar)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Words Sotto should know", systemImage: "character.book.closed")
        } description: {
            Text("Names, companies and terms you say, spelled your way.")
        } actions: {
            Button("Find My Words\u{2026}") { sheet = .learn }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One line about the model that listens for words.
struct DirectoryListeningStatus: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus
    @EnvironmentObject private var navigation: DashboardNavigation

    var body: some View {
        if !settings.vocabularyBoost {
            Text("Listening is off.").foregroundStyle(Theme.quiet)
            Button("Settings") { navigation.open("settings:boost") }.buttonStyle(.wordLink)
        } else {
            switch models.boost {
            case .ready: EmptyView()
            case .downloading(let fraction):
                Text("Downloading, \(Int(fraction * 100))%").foregroundStyle(Theme.quiet).monospacedDigit()
                ProgressView(value: fraction).frame(width: 120)
            case .loading:
                ProgressView().controlSize(.small)
                Text("Loading").foregroundStyle(Theme.quiet)
            case .notDownloaded:
                Text("Listening needs a 100 MB download.").foregroundStyle(Theme.quiet)
                Button("Download") { Task { await model.loadBoostModel() } }
            case .failed(let error):
                WarningLabel(error).lineLimit(1).help(error)
                Button("Try Again") { Task { await model.loadBoostModel() } }
            }
        }
    }
}
