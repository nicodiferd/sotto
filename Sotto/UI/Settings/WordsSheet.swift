import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Move my words to another Mac, and Bring in words from another Mac.
struct WordsSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    enum Way: String, Identifiable {
        case out, back
        var id: String { rawValue }
    }

    /// What is in the file, and what never is. The one sentence to decide by.
    static let inside = "The file holds your Directory with its misheard spellings, your snippets, styles per app, switches and shortcuts, and no dictation, meeting, note, voice or anything from your mail."

    let way: Way
    @State private var passphrase = ""
    @State private var again = ""
    @State private var chosen: URL?
    @State private var problem: String?
    @State private var done: String?
    @State private var isWorking = false

    /// `chosen` and `done` open it at a later step (pictures).
    init(_ way: Way, chosen: URL? = nil, done: String? = nil) {
        self.way = way
        _chosen = State(initialValue: chosen)
        _done = State(initialValue: done)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text(way == .out ? "Move my words to another Mac" : "Bring in words from another Mac")
                .font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let done { finished(done) } else if way == .out { out } else { back }
        }
        .padding(Theme.Space.s20)
        .frame(width: 480)
    }

    private func words(_ text: String) -> some View {
        Text(text).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Out

    @ViewBuilder private var out: some View {
        let file = WordsMove.pack(store, settings)
        words(Self.inside)
        words(file.isEmpty ? "There is nothing to take along yet." : "In it now: \(WordsMove.summary(file)). Names of people in your Directory go along.")
            .foregroundStyle(Theme.quiet)
        SecureField("Passphrase", text: $passphrase)
        SecureField("The same again", text: $again)
        words("At least \(WordsFile.shortestPassphrase) characters. You type it on the other Mac, and nobody can open the file without it.")
            .foregroundStyle(Theme.quiet)
        if let problem { WarningLabel(problem) }
        buttons("Save File\u{2026}", isReady: !file.isEmpty && passphrase.count >= WordsFile.shortestPassphrase && passphrase == again) { save(file) }
    }

    private func save(_ file: WordsFile) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "My words.\(WordsFile.ending)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let typed = passphrase
        work {
            let data = try file.locked(with: typed)
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } then: {
            done = "Saved as \u{201C}\(url.lastPathComponent)\u{201D}. On the other Mac, open Settings, Privacy, and choose Bring in words from another Mac."
        }
    }

    // MARK: Back

    @ViewBuilder private var back: some View {
        words("Adds what is not on this Mac yet. What is here already stays as it is, and you can take it all back.")
        HStack(spacing: Theme.Space.s8) {
            Button(chosen == nil ? "Choose File\u{2026}" : "Another File\u{2026}") { choose() }
            if let chosen { Text(chosen.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.quiet) }
        }
        SecureField("Passphrase", text: $passphrase).disabled(chosen == nil)
        if let problem { WarningLabel(problem) }
        buttons("Bring In", isReady: chosen != nil && !passphrase.isEmpty) { bringIn() }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = UTType(filenameExtension: WordsFile.ending).map { [$0] } ?? []
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        (chosen, problem) = (url, nil)
    }

    private func bringIn() {
        guard let chosen else { return }
        let typed = passphrase
        work {
            let size = try chosen.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= WordsFile.largest else { throw WordsFileError.notOurs }
            return try WordsFile.unlocked(try Data(contentsOf: chosen), with: typed)
        } then: { (file: WordsFile) in
            let brought = WordsMove.bringIn(file, store, settings)
            done = brought.isEmpty ? "Everything in this file is on this Mac already." : "Added \(brought.summary)."
        }
    }

    // MARK: Both

    private func finished(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            words(text)
            HStack {
                if way == .back, store.personal.brought != nil {
                    Button("Take Back") {
                        WordsMove.takeBack(store, settings)
                        done = "Taken back. What you changed since is still here."
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func buttons(_ title: String, isReady: Bool, _ action: @escaping () -> Void) -> some View {
        HStack {
            if isWorking { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(title, action: action).keyboardShortcut(.defaultAction).disabled(!isReady || isWorking || Practice.isOn)
        }
    }

    /// The passphrase takes a moment, away from the window.
    private func work<Result: Sendable>(_ job: @escaping @Sendable () throws -> Result, then: @escaping (Result) -> Void) {
        (isWorking, problem) = (true, nil)
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) { try job() }.value
                (passphrase, again) = ("", "")
                then(result)
            } catch {
                problem = error.localizedDescription
            }
            isWorking = false
        }
    }
}

/// The rows in Settings, Privacy.
struct WordsRows: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var personal: PersonalStore
    @State private var sheet: WordsSheet.Way?
    @State private var confirmTakeBack = false

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: Theme.Space.s8) {
                Button("Move my words to another Mac\u{2026}") { sheet = .out }
                Button("Bring in words from another Mac\u{2026}") { sheet = .back }
            }
        } label: {
            RowLabel("Another Mac", help: WordsSheet.inside)
        }
        .settingsRow("words")
        .sheet(item: $sheet) { WordsSheet($0) }
        if let brought = personal.brought {
            LabeledContent {
                Button("Take Back\u{2026}") { confirmTakeBack = true }
                    .confirmationDialog("Take back what was brought in?", isPresented: $confirmTakeBack) {
                        Button("Take Back", role: .destructive) { WordsMove.takeBack(store, settings) }
                    } message: {
                        Text(brought.question)
                    }
            } label: {
                Text("Brought in \(shortDate(brought.at))")
                Text(brought.summary)
            }
        }
    }
}
