import Foundation

/// The Directory's spellings: misheard forms and casing. In coding and AI
/// apps, also the names of the project ("dictation controller").
@MainActor
enum DirectoryStep {
    static func run(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        var draft = draft
        let result = spelled(draft.text, terms(tools), project(draft.context, tools), sparesAddresses: tools.settings.isOn(.names))
        draft.fixed = result.text
        // Cleanup is told how they are spelled.
        draft.kept += result.kept
        if !result.kept.isEmpty { draft.context.names = result.kept + (draft.context.names ?? []) }
        return draft
    }

    static func terms(_ tools: DictationTools) -> [VocabularyTerm] {
        tools.store.terms.filter(\.enabled)
    }

    static func project(_ context: DictationContext, _ tools: DictationTools) -> ProjectWords? {
        guard tools.settings.isOn(.projectWords), AppGroup(context.appKind) == .agents else { return nil }
        return context.projectWords
    }

    /// "vercel.com" and "src/redis" keep their small letters, although Vercel and
    /// Redis have a capital, and a file keeps its name. A Directory word that is an address itself counts.
    nonisolated private static func withAddresses(of text: String, in fixed: String, _ terms: [VocabularyTerm]) -> String {
        let (before, after) = (text.components(separatedBy: " "), fixed.components(separatedBy: " "))
        guard before.count == after.count else { return fixed }
        return zip(before, after).map { old, new in
            guard old != new else { return new }
            // A file stays a file: "list.ts" with "list" as a misheard Lyst.
            if let ending = SpokenForms.fileEnding(old), !terms.contains(where: { SpokenForms.fileEnding($0.text) == ending && new.localizedCaseInsensitiveContains($0.text) }) { return old }
            guard old.lowercased() == new.lowercased() else { return new }
            let bare = old.trimmingCharacters(in: .punctuationCharacters)
            guard bare.contains(where: { "./@".contains($0) }), !terms.contains(where: { $0.text.lowercased() == bare.lowercased() }) else { return new }
            return old
        }.joined(separator: " ")
    }

    /// The step itself, which listening ahead does on the side.
    nonisolated static func spelled(_ text: String, _ terms: [VocabularyTerm], _ project: ProjectWords?, sparesAddresses: Bool = true) -> (text: String, kept: [String]) {
        var fixed = VocabularyText.apply(terms, to: text)
        if sparesAddresses, fixed != text { fixed = withAddresses(of: text, in: fixed, terms) }
        guard let result = project?.apply(to: fixed) else { return (fixed, []) }
        return (result.text, result.kept)
    }
}
