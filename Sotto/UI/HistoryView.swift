import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var controller: DictationController

    @State var query = ""
    @State private var selection: String?
    @State private var found = SearchResults()

    private var isSearching: Bool { !SearchQuery(query).isEmpty }
    /// The matching line of each dictation found, by dictation.
    private var hits: [String: SearchHit] {
        Dictionary(found.hits.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
    }
    private var results: [Dictation] {
        guard isSearching else { return store.items }
        let items = Dictionary(store.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return found.hits.compactMap { items[$0.itemID] }
    }

    var body: some View {
        HSplitView {
            list
                .frame(minWidth: 260, idealWidth: 320, maxWidth: 420, maxHeight: .infinity)
            detail
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("History")
        .searchable(text: $query, placement: .toolbar, prompt: "Search your dictations")
        .searches(query, SearchFilter(source: .dictation, onePerItem: true), limit: 500, into: $found)
    }

    private var list: some View {
        let (results, hits) = (results, hits)
        return Group {
            if results.isEmpty, isSearching, found.typed != query {
                // The answer is a moment away: no flash of "No matches".
                Color.clear
            } else if results.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "No dictations yet" : "No matches",
                    systemImage: query.isEmpty ? "waveform" : "magnifyingglass",
                    description: Text(
                        query.isEmpty
                            ? "Press \(Hotkeys.dictateDescription) and speak. Everything you dictate is kept here."
                            : "Nothing in your history matches \u{201C}\(query)\u{201D}."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(results, selection: $selection) { item in
                    HistoryRow(item: item, hit: isSearching ? hits[item.id] : nil).tag(item.id)
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = selection, let item = store.item(id) {
            FoundDetail(
                source: .dictation, itemID: item.id, hit: isSearching ? hits[id] : nil, text: query,
                filter: SearchFilter(source: .dictation)
            ) { selection = nil }
            .id(item.id)
        } else {
            ContentUnavailableView(
                "Select a dictation",
                systemImage: "text.quote",
                description: Text("The corrected text and what you originally said are kept separately."))
        }
    }
}

private struct HistoryRow: View {
    let item: Dictation
    /// The part that matches a search, shown instead of the beginning.
    var hit: SearchHit?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hit.map(\.highlighted) ?? AttributedString(preview))
                .lineLimit(hit == nil ? 2 : 3)
                .foregroundStyle(item.status == .done ? .primary : .secondary)
            HStack(spacing: 6) {
                Text(item.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                if let app = item.targetApp { Text(AttributedString("· ") + (hit?.highlightedTitle ?? AttributedString(app))) }
                Spacer()
                if let remark = hit?.remark { Badge(text: remark, color: .secondary) }
                if item.recovered { Badge(text: "Recovered", color: Theme.accent) }
                if item.status == .failed { Badge(text: item.error == "Cancelled" ? "Cancelled" : "Failed", color: Theme.warning) }
                if !item.status.isFinished { Badge(text: "In progress", color: .secondary) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }

    private var preview: String {
        if item.unreadable { return "Encrypted with a different key" }
        let text = item.deliveredText
        if !text.isEmpty { return text }
        return item.error ?? "No text yet"
    }
}

struct Badge: View {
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

struct DictationDetail: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var controller: DictationController
    @EnvironmentObject private var models: ModelStatus

    let item: Dictation
    var match: MatchFocus?
    let onDelete: () -> Void
    @State private var confirmDelete = false
    @State private var editing = false

    var body: some View {
        MatchScroll(match: match) {
            VStack(alignment: .leading, spacing: 16) {
                meta
                if let error = item.error, item.status == .failed {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                }
                if let clean = item.cleanText {
                    TextBlock(title: "Corrected", caption: "What was put on your clipboard", text: clean, line: "text", match: match)
                }
                if !item.rawText.isEmpty {
                    TextBlock(
                        title: "Original",
                        caption: item.cleanText == nil
                            ? "Exactly what the speech model heard. This is what was delivered."
                            : "Exactly what the speech model heard, before any correction",
                        text: item.rawText, line: item.cleanText == nil ? "text" : "original", match: match)
                }
                actions
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $editing) { CorrectionSheet(item: item) }
        .confirmationDialog("Delete this dictation?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                store.delete(item.id)
                onDelete()
            }
        } message: {
            Text("The text and any saved audio are removed from this Mac. \(AppModel.shared.backups.staysInBackups("it", since: item.createdAt))")
        }
    }

    private var meta: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.createdAt, format: .dateTime.weekday(.wide).month(.wide).day().hour().minute())
                .font(.title3.weight(.semibold))
            Text(metaLine)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var metaLine: String {
        var parts = ["\(item.wordCount) words", formatDuration(item.duration)]
        if let app = item.targetApp { parts.append("in \(app)") }
        if item.pasted { parts.append("pasted") }
        if item.recovered { parts.append("recovered after a crash") }
        if item.audioFile != nil { parts.append("audio saved") }
        return parts.joined(separator: " · ")
    }

    private var actions: some View {
        HStack {
            if !item.rawText.isEmpty {
                Button("Polish Again") { controller.repolish(item.id) }
                    .disabled((models.polish != .ready && store.terms.isEmpty) || controller.phase.isBusy)
                    .help("Apply your dictionary and run grammar cleanup again on the original")
            }
            if !item.deliveredText.isEmpty {
                Button("Correct…") { editing = true }
                    .help("Fix what Sotto got wrong, and teach it the words")
            }
            if item.audioFile != nil {
                Button(item.rawText.isEmpty ? "Transcribe" : "Transcribe Again") { controller.retranscribe(item.id) }
                    .disabled(models.speech != .ready || controller.phase.isBusy)
                    .help("Transcribe the saved audio")
            }
            Spacer()
            Button("Delete", role: .destructive) { confirmDelete = true }
        }
    }
}

private struct TextBlock: View {
    let title: String
    let caption: String
    let text: String
    /// What the index calls this text.
    let line: String
    var match: MatchFocus?
    @State private var copied = false

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.headline)
                        Text(caption).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        OutputService.copy(text)
                        copied = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            copied = false
                        }
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .accessibilityLabel("Copy \(title.lowercased()) text")
                }
                Text(match?.highlighted(text, line: line) ?? AttributedString(text))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .matchAnchors(match?.anchors(in: text, line: line) ?? [])
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The user fixes a delivered dictation by hand. Words they changed are
/// offered as lessons for the Directory, so the same mistake is not made again.
private struct CorrectionSheet: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var controller: DictationController
    @Environment(\.dismiss) private var dismiss

    let item: Dictation
    @State private var text: String
    @State private var lessons: [Corrections.Change]?
    @State private var chosen = Set<String>()

    init(item: Dictation) {
        self.item = item
        _text = State(initialValue: item.deliveredText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let lessons {
                teach(lessons)
            } else {
                edit
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var edit: some View {
        Group {
            Text("Correct this dictation").font(.title2.weight(.semibold))
            Text("Fix the words Sotto got wrong. What it originally heard is kept.")
                .foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.body)
                .frame(height: 220)
                .padding(6)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func teach(_ lessons: [Corrections.Change]) -> some View {
        Group {
            Text("Remember these?").font(.title2.weight(.semibold))
            Text("Sotto will write them your way from now on.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(lessons) { lesson in
                    Toggle(isOn: Binding(
                        get: { chosen.contains(lesson.id) },
                        set: { if $0 { chosen.insert(lesson.id) } else { chosen.remove(lesson.id) } })
                    ) {
                        Text("Always write \u{201C}\(lesson.wanted)\u{201D} for \u{201C}\(lesson.heard)\u{201D}")
                        if English.isEveryday(lesson.heard) {
                            Text("\u{201C}\(lesson.heard)\u{201D} is an ordinary word. It would be replaced every time you say it.")
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Not Now") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Remember") {
                    let picked = lessons.filter { chosen.contains($0.id) }
                    store.saveTerms(
                        Corrections.terms(for: picked, existing: store.terms, isEveryday: English.isEverydayWord))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
    }

    private func save() {
        let before = item.deliveredText
        controller.saveEdit(item.id, text: text)
        let found = Corrections.changes(from: before, to: text, isEveryday: English.isEverydayWord)
        guard !found.isEmpty else {
            dismiss()
            return
        }
        // An ordinary word is left unticked: rewriting it everywhere is rarely wanted.
        chosen = Set(found.filter { !English.isEveryday($0.heard) }.map(\.id))
        lessons = found
    }
}
