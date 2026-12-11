import Foundation

/// `Sotto --learn` fills the dictionary from the terminal, the same way
/// Dictionary, Learn from My Data does, then quits. Uses the real history and
/// Keychain key, like a normal launch.
///
///     Sotto --learn --dry-run                 list suggestions, change nothing
///     Sotto --learn                           add the recommended suggestions
///     Sotto --learn --skip "a,b"              ...except these
///     Sotto --learn --add "Railway; gstack=G stack, gee stack"
///                                             ...plus these words (misheard spellings after "=");
///                                             a word already listed takes this spelling
///
/// The running app reads the dictionary at launch, so relaunch it afterwards.
@MainActor
enum LearnCommand {
    static var isRequested: Bool { CommandLine.arguments.contains("--learn") }

    private static func argument(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    static func run(model: AppModel) async -> Int32 {
        let store = model.store
        let readable = store.items.filter { !$0.unreadable }
        // A history that exists but cannot be read means the wrong key: change nothing.
        if !store.items.isEmpty && readable.isEmpty {
            print("Sotto cannot read its history with the current key. Nothing was changed.")
            return 1
        }
        let dryRun = CommandLine.arguments.contains("--dry-run")
        let skipped = Set(splitAliases(argument(after: "--skip") ?? "").map(VocabularyText.key))

        let sources = VocabularyMiner.Sources(projectsFolder: model.settings.projectsFolder)
        let sotto = readable.filter { !$0.rawText.isEmpty }
            .map { VocabularyMiner.SottoText(raw: $0.rawText, delivered: $0.deliveredText) }
        let existing = store.terms
        let (corpus, counts) = await Task.detached(priority: .userInitiated) {
            let corpus = VocabularyMiner.read(sources, sotto: sotto)
            return (corpus, VocabularyMiner.count(corpus))
        }.value
        let suggestions = await VocabularyMiner.suggest(counts, corpus: corpus, existing: existing)

        print(corpus.notes.joined(separator: "\n"))
        print("\(existing.count) words already in the dictionary")
        for term in existing {
            let aliases = term.aliases.isEmpty ? "" : "  (misheard as \(term.aliases.joined(separator: ", ")))"
            print("  = \(term.text)\(aliases)")
        }
        print("\(suggestions.count) suggestions, + marks the recommended ones:")
        for suggestion in suggestions {
            let mark = !suggestion.recommended ? " " : skipped.contains(suggestion.key) ? "-" : "+"
            let aliases = suggestion.aliases.isEmpty ? "" : "  (misheard as \(suggestion.aliases.joined(separator: ", ")))"
            let update = suggestion.existingID == nil ? "" : "  [new spellings]"
            print("\(mark) \(suggestion.text)\(aliases)\(update)  \(suggestion.evidence)")
        }

        let chosen = suggestions.filter { $0.recommended && !skipped.contains($0.key) }
        var changed = VocabularyMiner.terms(from: chosen, existing: existing)
        for entry in (argument(after: "--add") ?? "").split(separator: ";") {
            let parts = entry.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let text = parts.first, !text.isEmpty else { continue }
            let aliases = parts.count > 1 ? splitAliases(parts[1]) : []
            let key = VocabularyText.key(text)
            if let index = changed.firstIndex(where: { $0.key == key }) {
                changed[index].text = text
                changed[index].aliases = mergeAliases(changed[index].aliases, aliases, excluding: text)
                changed[index].fixCase = !English.isEveryday(text)
            } else if var term = existing.first(where: { $0.key == key }) {
                term.text = text
                term.aliases = mergeAliases(term.aliases, aliases, excluding: text)
                term.fixCase = !English.isEveryday(text)
                changed.append(term)
            } else {
                changed.append(
                    VocabularyTerm(
                        text: text, aliases: mergeAliases([], aliases, excluding: text), source: .manual,
                        fixCase: !English.isEveryday(text)))
            }
        }

        if dryRun {
            print("Dry run: would add or update \(changed.count) words. Nothing was changed.")
            return 0
        }
        store.saveTerms(changed)
        print("Saved \(changed.count) words. The dictionary now has \(store.terms.count). Relaunch Sotto to use them.")
        return 0
    }
}
