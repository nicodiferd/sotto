import SwiftUI

/// Phrases that stand for stored texts.
struct SnippetsPage: View {
    @EnvironmentObject private var personal: PersonalStore
    @State private var editing: Snippet?
    @State private var selection: String?
    @State private var deleted: Snippet?
    @State private var note: String?

    private var sorted: [Snippet] { personal.snippets.sorted { $0.phrase.localizedCaseInsensitiveCompare($1.phrase) == .orderedAscending } }

    var body: some View {
        VStack(spacing: 0) {
            PaneBar {
                Text("Say the phrase alone, or \u{201C}insert\u{201D} and the phrase in a sentence.").font(.callout).foregroundStyle(Theme.quiet).lineLimit(2)
                Spacer(minLength: Theme.Space.s12)
                if hasWispr { Button("Import from Wispr Flow", action: importWispr) }
                Button("New Snippet\u{2026}") { editing = Snippet(phrase: "", text: "") }
            }
            if sorted.isEmpty {
                ContentUnavailableView {
                    Label("No snippets yet", systemImage: "text.badge.plus")
                } description: {
                    Text("Say \u{201C}my work address\u{201D} and the whole address is pasted.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(sorted, selection: $selection) { snippet in
                    VStack(alignment: .leading, spacing: Theme.Space.s2) {
                        Text(snippet.phrase).lineLimit(1)
                        Text(snippet.text.replacingOccurrences(of: "\n", with: " ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .padding(.vertical, Theme.Space.s4)
                    .tag(snippet.id)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let one = personal.snippets.first(where: { ids.contains($0.id) }) {
                        Button("Edit\u{2026}") { editing = one }
                        Button("Delete", role: .destructive) { delete(one) }
                    }
                } primaryAction: { ids in
                    editing = personal.snippets.first { ids.contains($0.id) }
                }
                .onDeleteCommand { if let one = personal.snippets.first(where: { $0.id == selection }) { delete(one) } }
            }
            Divider()
            HStack(spacing: Theme.Space.s8) {
                if let deleted {
                    Text("\u{201C}\(deleted.phrase)\u{201D} deleted.").lineLimit(1)
                    Button("Undo") {
                        personal.save(deleted)
                        self.deleted = nil
                    }
                    .keyboardShortcut("z", modifiers: .command)
                } else {
                    Text(note ?? counted(sorted.count, "snippet")).foregroundStyle(Theme.quiet)
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(.horizontal, Theme.Space.s20)
            .padding(.vertical, Theme.Space.s8)
            .frame(minHeight: 38)
            .background(.bar)
        }
        .sheet(item: $editing) { SnippetEditor(snippet: $0) }
    }

    private func delete(_ snippet: Snippet) {
        personal.deleteSnippet(snippet.id)
        deleted = snippet
        selection = nil
    }

    private var hasWispr: Bool { FileManager.default.fileExists(atPath: VocabularyMiner.wisprFlowDatabase.path) }

    private func importWispr() {
        Task {
            let found = await Task.detached { VocabularyMiner.wisprSnippets(VocabularyMiner.wisprFlowDatabase) }.value
            let new = found.filter { one in !personal.snippets.contains { Snippets.words($0.phrase) == Snippets.words(one.phrase) } }
            personal.save(personal.snippets + new)
            note = new.isEmpty ? "Nothing new in Wispr Flow" : new.count == 1 ? "1 snippet imported" : "\(new.count) snippets imported"
        }
    }
}

struct SnippetEditor: View {
    @EnvironmentObject private var personal: PersonalStore
    @Environment(\.dismiss) private var dismiss
    let snippet: Snippet
    @State private var phrase: String
    @State private var text: String

    init(snippet: Snippet) {
        self.snippet = snippet
        _phrase = State(initialValue: snippet.phrase)
        _text = State(initialValue: snippet.text)
    }

    private var problem: String? {
        guard !phrase.isEmpty else { return nil }
        return Snippets.problem(with: phrase, others: personal.snippets.filter { $0.id != snippet.id }, isEveryday: English.isEveryday)
    }
    private var isTaken: Bool { personal.snippets.contains { $0.id != snippet.id && Snippets.words($0.phrase) == Snippets.words(phrase) } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text(snippet.phrase.isEmpty ? "New snippet" : "Edit snippet").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 4) {
                Text("When I say")
                TextField("When I say", text: $phrase, prompt: Text("my work address")).labelsHidden().textFieldStyle(.roundedBorder)
                if let problem {
                    WarningLabel(problem).font(.callout)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                    Text("Paste")
                    Spacer(minLength: Theme.Space.s12)
                    Menu("Add") {
                        ForEach(Snippets.Field.allCases, id: \.self) { field in
                            Button(field.title) { text += field.mark }
                        }
                    }
                    .fixedSize()
                    .help("Adds something that is filled in when the snippet is pasted")
                }
                TextEditor(text: $text)
                    .font(.body)
                    .frame(minHeight: 150)
                    .padding(Theme.Space.s4)
                    .background(.background, in: RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous).strokeBorder(.separator))
                    .accessibilityLabel("Paste")
                if text.contains(Snippets.Field.clipboard.mark) {
                    if Practice.isOn || ClipboardSnapshot.mayRead(.general) {
                        Text("The clipboard text is pasted, but not kept in History.").font(.caption).foregroundStyle(Theme.quiet)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                            WarningLabel("Until you allow the clipboard in macOS, {clipboard} stays in the text.").font(.callout)
                            Spacer(minLength: Theme.Space.s12)
                            Button("Open Settings") { OutputService.openPasteboardSettings() }
                        }
                    }
                }
                if text.count > Snippets.longestText { Text("\(text.count) characters, \(Snippets.longestText) at most.").font(.callout) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    var one = snippet
                    one.phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
                    one.text = text
                    personal.save(one)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(Snippets.words(phrase).isEmpty || text.isEmpty || isTaken || text.count > Snippets.longestText)
            }
        }
        .padding(Theme.Space.s20)
        .frame(width: 480)
    }
}
