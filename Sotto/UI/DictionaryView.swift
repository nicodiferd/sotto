import AppKit
import SwiftUI

/// The Directory: the people, companies, software and terms Sotto should hear
/// and spell the way the user does, plus the spellings the speech model got wrong.
struct DictionaryView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus
    @EnvironmentObject private var navigation: DashboardNavigation

    @State private var query = ""
    @State private var newText = ""
    @State private var newAliases = ""
    @State private var selection = Set<String>()
    @State private var editing: VocabularyTerm?
    @State private var showLearn = false
    @State private var showSurvey = false
    /// nil shows every kind.
    @State private var filter: VocabularyTerm.Kind?
    @State private var newKind = VocabularyTerm.Kind.term

    private var terms: [VocabularyTerm] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let all = store.terms.filter { filter == nil || $0.kind == filter }
            .sorted { $0.text.localizedCaseInsensitiveCompare($1.text) == .orderedAscending }
        guard !needle.isEmpty else { return all }
        return all.filter {
            $0.text.localizedCaseInsensitiveContains(needle)
                || $0.note.localizedCaseInsensitiveContains(needle)
                || $0.pack.localizedCaseInsensitiveContains(needle)
                || $0.aliases.contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            Divider()
            list
        }
        .navigationTitle("Directory")
        .searchable(text: $query, placement: .toolbar, prompt: "Search your directory")
        .toolbar {
            ToolbarItem {
                Button { navigation.openPerson(named: SearchItem.me) } label: {
                    Label("Your Page", systemImage: "person.crop.circle")
                }
                .help("Your meetings, what you said and what you took on")
            }
            ToolbarItem {
                Button {
                    showLearn = true
                } label: {
                    Label("Learn from My Data", systemImage: "sparkles")
                }
                .help("Find the words you use in Wispr Flow, Sotto, Claude Code and your project folders")
            }
            ToolbarItem {
                Button {
                    showSurvey = true
                } label: {
                    Label("Survey This Mac", systemImage: "desktopcomputer")
                }
                .help("Find the software you work with and the words that go with it")
            }
        }
        .sheet(item: $editing) { term in
            TermEditor(term: term)
        }
        .sheet(isPresented: $showLearn) {
            LearnSheet()
        }
        .sheet(isPresented: $showSurvey) {
            SurveySheet()
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Who and what you talk about")
                        .font(.title3.weight(.semibold))
                    // No vertical fixedSize here: outside a scroll view it would make
                    // the window's minimum height the text's height at zero width.
                    Text(
                        "The people, companies, software and terms you mention. Sotto listens for them while transcribing, rewrites the ways it misheard them, and tells the cleanup model how to spell them."
                    )
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                }
                Spacer(minLength: 16)
                if store.terms.isEmpty {
                    Button("Learn from My Data…") { showLearn = true }
                        .buttonStyle(.borderedProminent)
                }
            }
            HStack(spacing: 8) {
                Picker("Kind", selection: $newKind) {
                    ForEach(VocabularyTerm.Kind.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                TextField("Word or name, as you want it spelled", text: $newText)
                    .frame(minWidth: 180)
                    .onSubmit(add)
                TextField("Misheard as (optional, comma separated)", text: $newAliases)
                    .frame(minWidth: 220)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(newText.trimmingCharacters(in: .whitespaces).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                Picker("Show", selection: $filter) {
                    Text("All").tag(VocabularyTerm.Kind?.none)
                    ForEach([VocabularyTerm.Kind.person, .company, .software, .term]) {
                        Text($0.plural).tag(VocabularyTerm.Kind?.some($0))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
            }
            boostStatus
                .font(.callout)
        }
    }

    @ViewBuilder private var boostStatus: some View {
        if !settings.vocabularyBoost {
            HStack(spacing: 6) {
                Label("Listening for these words is off. Spellings are still fixed after transcription.",
                    systemImage: "ear.trianglebadge.exclamationmark")
                    .foregroundStyle(.secondary)
                Button("Settings") { navigation.tab = .settings }
                    .buttonStyle(.wordLink)
            }
        } else if store.terms.isEmpty {
            EmptyView()
        } else {
            switch models.boost {
            case .ready:
                Label(
                    "Listening for \(models.boostedTerms) word\(models.boostedTerms == 1 ? "" : "s") while transcribing",
                    systemImage: "ear"
                )
                .foregroundStyle(Theme.success)
            case .downloading(let fraction):
                HStack(spacing: 8) {
                    Text("Downloading the word listening model (about 100 MB), \(Int(fraction * 100))%")
                        .foregroundStyle(.secondary)
                    ProgressView(value: fraction).frame(width: 120)
                }
            case .loading:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading the word listening model").foregroundStyle(.secondary)
                }
            case .notDownloaded:
                Button("Download the Word Listening Model (about 100 MB)") {
                    Task { await model.loadBoostModel() }
                }
            case .failed(let error):
                HStack(spacing: 6) {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                        .lineLimit(2)
                    Button("Retry") { Task { await model.loadBoostModel() } }
                }
            }
        }
    }

    // MARK: List

    @ViewBuilder private var list: some View {
        if terms.isEmpty {
            ContentUnavailableView(
                query.isEmpty ? (filter == nil ? "Your directory is empty" : "Nothing here yet") : "No matches",
                systemImage: query.isEmpty ? "character.book.closed" : "magnifyingglass",
                description: Text(
                    query.isEmpty
                        ? "Add a word above, or let Sotto find the ones you use in your Wispr Flow history, past dictations, Claude Code prompts and project folders."
                        : "Nothing in your directory matches \u{201C}\(query)\u{201D}."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Table(terms, selection: $selection) {
                TableColumn("Word") { term in
                    HStack(spacing: 6) {
                        Text(term.text)
                            .fontWeight(.medium)
                            .foregroundStyle(term.enabled ? .primary : .secondary)
                        if term.kind == .person {
                            Button { navigation.openPerson(named: term.text) } label: {
                                Label("Open \(term.text)\u{2019}s Page", systemImage: "chevron.right.circle")
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Meetings, quotes and action items of \(term.text) (\u{2318}I)")
                        }
                    }
                }
                TableColumn("Kind") { term in
                    Text(term.pack.isEmpty ? term.kind.title : "\(term.kind.title) · \(term.pack)")
                        .foregroundStyle(.secondary)
                        .help(term.note)
                }
                .width(min: 70, ideal: 110, max: 180)
                TableColumn("Also heard as") { term in
                    Text(term.aliases.joined(separator: ", "))
                        .foregroundStyle(.secondary)
                        .help(term.aliases.joined(separator: ", "))
                }
                TableColumn("Voice") { term in
                    if term.knowsVoice {
                        Image(systemName: "waveform")
                            .foregroundStyle(.secondary)
                            .help("Sotto knows this voice")
                            .accessibilityLabel("Sotto knows this voice")
                    }
                }
                .width(40)
                TableColumn("From") { term in
                    Text(term.source.title).foregroundStyle(.secondary)
                }
                .width(min: 90, ideal: 120, max: 160)
                TableColumn("On") { term in
                    Toggle("Use \(term.text)", isOn: enabledBinding(term))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                }
                .width(34)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let person = person(ids) {
                    Button("Open Page") { navigation.openPerson(named: person.text) }
                }
                Button("Edit…") {
                    if let id = ids.first { editing = store.terms.first { $0.id == id } }
                }
                .disabled(ids.count != 1)
                Menu("Set Kind") {
                    ForEach(VocabularyTerm.Kind.allCases) { kind in
                        Button(kind.title) {
                            store.saveTerms(
                                store.terms.filter { ids.contains($0.id) }.map {
                                    var term = $0
                                    term.kind = kind
                                    return term
                                })
                        }
                    }
                }
                if store.terms.contains(where: { ids.contains($0.id) && $0.knowsVoice }) {
                    Button("Forget Voice") { store.forgetVoices(of: ids) }
                        .help(BackupService.voiceStays)
                }
                Button(ids.count > 1 ? "Delete \(ids.count) Entries" : "Delete", role: .destructive) {
                    store.deleteByHand(ids)
                    selection.subtract(ids)
                }
            } primaryAction: { ids in
                if ids.count == 1, let id = ids.first { editing = store.terms.first { $0.id == id } }
            }
            .background {
                Button("Open Page") { if let person = person(selection) { navigation.openPerson(named: person.text) } }
                    .keyboardShortcut("i", modifiers: .command)
                    .disabled(person(selection) == nil)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .onDeleteCommand {
                store.deleteByHand(selection)
                selection.removeAll()
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text("\(store.terms.count) entries · double-click to edit · Delete removes the selection")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.bar)
            }
        }
    }

    private func person(_ ids: Set<String>) -> VocabularyTerm? {
        guard ids.count == 1 else { return nil }
        return store.terms.first { ids.contains($0.id) && $0.kind == .person }
    }

    private func enabledBinding(_ term: VocabularyTerm) -> Binding<Bool> {
        Binding(
            get: { store.terms.first { $0.id == term.id }?.enabled ?? term.enabled },
            set: { value in
                var updated = term
                updated.enabled = value
                store.saveTerms([updated])
            })
    }

    private func add() {
        let text = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let aliases = splitAliases(newAliases)
        if var existing = store.terms.first(where: { $0.key == VocabularyText.key(text) }) {
            existing.text = text
            existing.aliases = mergeAliases(existing.aliases, aliases, excluding: text)
            existing.fixCase = !English.isEveryday(text)
            existing.kind = newKind
            store.saveTerms([existing])
        } else {
            store.saveTerms([
                VocabularyTerm(
                    text: text, aliases: mergeAliases([], aliases, excluding: text), source: .manual,
                    fixCase: !English.isEveryday(text), kind: newKind)
            ])
        }
        newText = ""
        newAliases = ""
    }
}

// MARK: - Editor

struct TermEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    let term: VocabularyTerm
    @State private var text: String
    @State private var aliases: String
    @State private var enabled: Bool
    @State private var kind: VocabularyTerm.Kind
    @State private var note: String

    init(term: VocabularyTerm) {
        _kind = State(initialValue: term.kind)
        _note = State(initialValue: term.note)
        self.term = term
        _text = State(initialValue: term.text)
        _aliases = State(initialValue: term.aliases.joined(separator: ", "))
        _enabled = State(initialValue: term.enabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text("Edit word").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Form {
                TextField("Spelled", text: $text)
                Picker("Kind", selection: $kind) {
                    ForEach(VocabularyTerm.Kind.allCases) { Text($0.title).tag($0) }
                }
                TextField("Note", text: $note, prompt: Text("Who or what this is, optional"))
                TextField("Misheard as", text: $aliases, prompt: Text("Comma separated"))
                Toggle("Use this word", isOn: $enabled)
                LabeledContent("From", value: term.source.title)
                if let voice {
                    LabeledContent("Voice") {
                        HStack {
                            Text(voice)
                                .foregroundStyle(.secondary)
                            Button("Forget Voice") { store.forgetVoices(of: [term.id]) }
                                .help(BackupService.voiceStays)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            if AppSettings.shared.isOn(.newDirectory), let risky {
                WarningLabel("\u{201C}\(risky)\u{201D} is an ordinary word. It is replaced every time you say it.")
                    .font(.callout)
            }
            Text("Misheard spellings are replaced with this word in every dictation.")
                .font(.caption)
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Delete", role: .destructive) {
                    if AppSettings.shared.isOn(.newDirectory) { store.removeTerms([term.id]) } else { store.deleteByHand([term.id]) }
                    dismiss()
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    /// A misheard spelling that is ordinary English.
    private var risky: String? { splitAliases(aliases).first(where: English.isEveryday) }

    /// "Known from 3 meetings", or nil when Sotto has not heard this person.
    private var voice: String? {
        guard let now = store.terms.first(where: { $0.id == term.id }), now.knowsVoice else { return nil }
        let count = now.voiceCount ?? now.voiceProfile.occasions
        return count == 1 ? "Known from 1 meeting" : "Known from \(count) meetings"
    }

    private func save() {
        // The voice may have been forgotten while this sheet was open.
        var updated = store.terms.first { $0.id == term.id } ?? term
        updated.rename(to: text.trimmingCharacters(in: .whitespacesAndNewlines))
        updated.aliases = mergeAliases([], splitAliases(aliases), excluding: updated.text)
        updated.enabled = enabled
        updated.kind = kind
        updated.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.fixCase = !English.isEveryday(updated.text)
        store.saveTerms([updated])
        dismiss()
    }
}

// MARK: - Learn

/// Reads the user's own history and proposes words to add. Nothing is added
/// until the user reviews the list.
struct LearnSheet: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    private enum Stage {
        case choose
        case reading
        case review([VocabularyMiner.Suggestion], notes: [String])
    }

    @State private var stage = Stage.choose
    @State private var useWispr = FileManager.default.fileExists(atPath: VocabularyMiner.wisprFlowDatabase.path)
    @State private var useSotto = true
    @State private var useClaude = FileManager.default.fileExists(atPath: VocabularyMiner.claudeFolder.path)
    @State private var useProjects = true
    @State private var selected = Set<String>()

    init() {}

    /// Opens straight on the review list (self-test screenshots).
    init(reviewing suggestions: [VocabularyMiner.Suggestion], notes: [String]) {
        _stage = State(initialValue: .review(suggestions, notes: notes))
        _selected = State(initialValue: Set(suggestions.filter(\.recommended).map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text("Find the words you use").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            switch stage {
            case .choose: chooser
            case .reading: reading
            case .review(let suggestions, let notes): review(suggestions, notes: notes)
            }
        }
        .padding(Theme.Space.s20)
        .frame(width: 680, height: 600)
    }

    // MARK: Choose

    private var chooser: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text("Sotto looks for names and terms you say or type often. Everything is read on this Mac, and nothing is changed in those apps.")
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                Toggle(isOn: $useWispr) {
                    Text("Wispr Flow")
                    Text("Your dictations and the words you taught it")
                }
                .disabled(!FileManager.default.fileExists(atPath: VocabularyMiner.wisprFlowDatabase.path))
                Toggle(isOn: $useSotto) {
                    Text("Sotto history")
                    Text(counted(store.items.filter { !$0.rawText.isEmpty }.count, "dictation"))
                }
                Toggle(isOn: $useClaude) {
                    Text("Claude Code conversations")
                    Text("Only what you wrote yourself")
                }
                .disabled(!FileManager.default.fileExists(atPath: VocabularyMiner.claudeFolder.path))
                Toggle(isOn: $useProjects) {
                    Text("Project folder names")
                    Text(settings.projectsFolder.path)
                }
                if useProjects {
                    LabeledContent("Projects folder") {
                        Button("Change…", action: chooseFolder)
                    }
                }
            }
            .formStyle(.grouped)
            Spacer()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Find Words", action: scan)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!(useWispr || useSotto || useClaude || useProjects))
            }
        }
    }

    private var reading: some View {
        VStack(spacing: 12) {
            Spacer()
            ProgressView()
            Text("Reading your history")
                .foregroundStyle(Theme.quiet)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Review

    private func review(_ suggestions: [VocabularyMiner.Suggestion], notes: [String]) -> some View {
        let newWords = suggestions.filter { $0.existingID == nil }
        let newSpellings = suggestions.filter { $0.existingID != nil }
        return VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text(notes.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
            if suggestions.isEmpty {
                ContentUnavailableView(
                    "Nothing new", systemImage: "checkmark.circle",
                    description: Text("Your Directory already has the words found."))
            } else {
                HStack {
                    Text("\(selected.count) of \(suggestions.count) selected")
                        .font(.callout)
                    Spacer()
                    Button("Select All") { selected = Set(suggestions.map(\.id)) }
                    Button("Select None") { selected.removeAll() }
                }
                List {
                    if !newSpellings.isEmpty {
                        Section("Misheard spellings of words you have") {
                            ForEach(newSpellings) { row($0) }
                        }
                    }
                    if !newWords.isEmpty {
                        Section("New words") {
                            ForEach(newWords) { row($0) }
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
            HStack {
                Button("Back") { stage = .choose }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(selected.isEmpty ? "Add" : "Add \(selected.count)") { apply(suggestions) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty)
            }
        }
    }

    private func row(_ suggestion: VocabularyMiner.Suggestion) -> some View {
        Toggle(isOn: Binding(
            get: { selected.contains(suggestion.id) },
            set: { if $0 { selected.insert(suggestion.id) } else { selected.remove(suggestion.id) } }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Space.s8) {
                    Text(suggestion.text)
                    if !suggestion.aliases.isEmpty {
                        Text("misheard as \(suggestion.aliases.joined(separator: ", "))")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(suggestion.evidence)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 2)
    }

    // MARK: Actions

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = settings.projectsFolder
        panel.prompt = "Use This Folder"
        if panel.runModal() == .OK, let url = panel.url {
            settings.projectsFolderPath = url.path
        }
    }

    private func scan() {
        stage = .reading
        // Whoever used this once agreed to these being read. A No stays a No.
        if useWispr || useClaude, settings[.learnsFromOthers] == .undecided { settings[.learnsFromOthers] = .yes }
        let sources = VocabularyMiner.Sources(
            wisprFlow: useWispr, sottoHistory: useSotto, claudeCode: useClaude,
            projectsFolder: useProjects ? settings.projectsFolder : nil)
        let sotto = store.items.filter { !$0.unreadable && !$0.rawText.isEmpty }
            .map { VocabularyMiner.SottoText(raw: $0.rawText, delivered: $0.deliveredText) }
        let existing = store.terms
        Task {
            let (corpus, counts) = await Task.detached(priority: .userInitiated) {
                let corpus = VocabularyMiner.read(sources, sotto: sotto)
                return (corpus, VocabularyMiner.count(corpus))
            }.value
            let suggestions = await VocabularyMiner.suggest(counts, corpus: corpus, existing: existing)
            selected = Set(suggestions.filter(\.recommended).map(\.id))
            stage = .review(suggestions, notes: corpus.notes)
        }
    }

    private func apply(_ suggestions: [VocabularyMiner.Suggestion]) {
        let chosen = suggestions.filter { selected.contains($0.id) }
        store.saveTerms(VocabularyMiner.terms(from: chosen, existing: store.terms))
        dismiss()
    }
}

// MARK: - Survey

/// Finds the software on this Mac, lets the user pick what they work with,
/// and builds a word pack for each. Nothing is added without review.
struct SurveySheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus
    @Environment(\.dismiss) private var dismiss

    private enum Stage {
        case reading
        case inventory
        case building(done: Int, total: Int, current: String)
        case review
    }

    @State private var stage = Stage.reading
    @State private var software: [MacSurvey.Software] = []
    @State private var counts = VocabularyMiner.Counts()
    @State private var chosen = Set<String>()
    @State private var query = ""
    @State private var showUnmentioned = false
    @State private var packs: [WordPack.Entry] = []
    @State private var chosenWords = Set<String>()
    @State private var building: Task<Void, Never>?

    init() {}

    /// Opens straight on a list (self-test screenshots).
    init(software: [MacSurvey.Software], packs: [WordPack.Entry] = []) {
        _software = State(initialValue: software)
        _chosen = State(initialValue: Set(software.filter { $0.mentions >= 2 && !$0.known }.map(\.id)))
        _packs = State(initialValue: packs)
        _chosenWords = State(initialValue: Set(packs.filter(\.used).map(\.id)))
        _stage = State(initialValue: packs.isEmpty ? .inventory : .review)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text("Add the apps you use").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            switch stage {
            case .reading: reading
            case .inventory: inventory
            case .building(let done, let total, let current): progress(done, total, current)
            case .review: review
            }
        }
        .padding(Theme.Space.s20)
        .frame(width: 680, height: 620)
        .task { if software.isEmpty { await read() } }
    }

    private var reading: some View {
        VStack(spacing: 12) {
            Spacer()
            ProgressView()
            Text("Reading the names of your apps and tools")
                .foregroundStyle(Theme.quiet)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Inventory

    private var shown: [MacSurvey.Software] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return software.filter {
            (showUnmentioned || $0.mentions > 0 || chosen.contains($0.id))
                && (needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle))
        }
    }

    private var inventory: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text("Select what you work with. Sotto adds each name to your Directory, and the words that go with it if you like.")
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Filter", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                Toggle("Show all", isOn: $showUnmentioned).help("Also what you have not mentioned")
                Spacer()
                Text("\(chosen.count) selected").foregroundStyle(.secondary)
            }
            List(shown) { item in
                Toggle(isOn: Binding(
                    get: { chosen.contains(item.id) },
                    set: { if $0 { chosen.insert(item.id) } else { chosen.remove(item.id) } })
                ) {
                    HStack(spacing: Theme.Space.s8) {
                        Text(item.name)
                        if item.known {
                            Text("in your Directory").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text(item.evidence)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            if models.polish != .ready {
                Text("Words for each app need the cleanup model. Without it, only the names are added.")
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Names Only") {
                    addNames()
                    dismiss()
                }
                .disabled(chosen.isEmpty)
                Button("Add with Words", action: build)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || models.polish != .ready)
            }
        }
    }

    // MARK: Packs

    private func progress(_ done: Int, _ total: Int, _ current: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .frame(width: 320)
            Text("Finding words for \(current), \(done + 1) of \(total)")
                .foregroundStyle(Theme.quiet)
            Button("Stop and Review") {
                building?.cancel()
                stage = .review
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var review: some View {
        let groups = Dictionary(grouping: packs, by: \.software)
        let names = groups.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text("Some of these may be wrong. Words you have said or typed are selected.")
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
            if packs.isEmpty {
                ContentUnavailableView(
                    "No words to add", systemImage: "checkmark.circle",
                    description: Text("The names are in your Directory."))
            } else {
                HStack {
                    Text("\(chosenWords.count) of \(packs.count) selected").font(.callout)
                    Spacer()
                    Button("Select All") { chosenWords = Set(packs.map(\.id)) }
                    Button("Select None") { chosenWords.removeAll() }
                }
                List {
                    ForEach(names, id: \.self) { name in
                        Section(name) {
                            ForEach(groups[name] ?? []) { entry in
                                Toggle(isOn: Binding(
                                    get: { chosenWords.contains(entry.id) },
                                    set: { if $0 { chosenWords.insert(entry.id) } else { chosenWords.remove(entry.id) } })
                                ) {
                                    HStack(spacing: Theme.Space.s8) {
                                        Text(entry.text)
                                        if entry.used {
                                            Text("you use this").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
            HStack {
                Spacer()
                Button(packs.isEmpty ? "Done" : "Skip") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if !packs.isEmpty {
                    Button("Add \(chosenWords.count)") {
                        store.saveTerms(WordPack.terms(from: packs.filter { chosenWords.contains($0.id) }))
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosenWords.isEmpty)
                }
            }
        }
    }

    // MARK: Actions

    private func read() async {
        let folder = settings.projectsFolder
        let sources = VocabularyMiner.Sources(projectsFolder: folder)
        let sotto = store.items.filter { !$0.unreadable && !$0.rawText.isEmpty }
            .map { VocabularyMiner.SottoText(raw: $0.rawText, delivered: $0.deliveredText) }
        let (found, counted) = await Task.detached(priority: .userInitiated) {
            let corpus = VocabularyMiner.read(sources, sotto: sotto)
            return (MacSurvey.read(projectsFolder: folder), VocabularyMiner.count(corpus))
        }.value
        counts = counted
        software = MacSurvey.rank(found, counts: counted, existing: store.terms)
        chosen = Set(software.filter { $0.mentions >= 2 && !$0.known }.map(\.id))
        stage = .inventory
    }

    private func addNames() {
        let picked = software.filter { chosen.contains($0.id) }
        store.saveTerms(MacSurvey.terms(from: picked, existing: store.terms, isEveryday: English.isEveryday))
    }

    private func build() {
        addNames()
        let picked = software.filter { chosen.contains($0.id) }
        packs = []
        building = Task {
            for (index, item) in picked.enumerated() {
                if Task.isCancelled { return }
                stage = .building(done: index, total: picked.count, current: item.name)
                let existing = Set(store.terms.map(\.key)).union(packs.map { VocabularyText.key($0.text) })
                let pack = await WordPack.build(
                    for: item.name, existing: existing, counts: counts, cleaner: model.cleaner)
                if Task.isCancelled { return }
                packs.append(contentsOf: pack)
            }
            chosenWords = Set(packs.filter(\.used).map(\.id))
            stage = .review
        }
    }
}
