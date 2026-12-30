import Foundation

/// Makes the text fit what is around the cursor. Fills `draft.inserted`.
/// The field is read again here: a lot can happen between key down and now.
@MainActor
enum FitStep {
    static func run(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        guard let place = OutputService.outlet.landing, let front = place.front(), tools.settings.isOn(.cursorContext),
            ContextReader.mayRead(draft.context.bundleID, tools.settings), draft.context.processID.map({ $0 == front }) ?? true
        else { return draft }
        var draft = draft
        let focus = await place.focus(front, draft.context.bundleID)
        draft.focus = focus
        let fitted = fit(draft.text, focus, draft, tools)
        draft.inserted = fitted == draft.text ? nil : fitted
        return draft
    }

    static func fit(_ text: String, _ focus: ContextReader.Focus, _ draft: Draft, _ tools: DictationTools) -> String {
        // A snippet goes in as it is stored.
        if draft.isExact { return PersonalStep.filled(text, draft) }
        let text = PersonalStep.filled(text, draft)
        guard tools.settings.isOn(.cursorContext), tools.settings.isOn(.cursorFit) else { return text }
        // What a terminal shows is its output, not the line being typed.
        guard draft.context.appKind != .terminal, focus.around.kind.takesText, let before = focus.around.before, let after = focus.around.after
        else { return text }
        // A chat message goes on: the dictation before this one ended a sentence,
        // only without its period. It gets it back now.
        let goesOn = PersonalStep.followsOwnMessage(before, draft)
        let ended = goesOn ? before.trimmingCharacters(in: .whitespacesAndNewlines) + "." + (before.last?.isWhitespace == true ? " " : "") : before
        let fitted = CursorFit.fit(
            text, before: ended, after: after, isSearch: focus.around.kind == .search,
            keeps: { keepsCapital($0, in: text, terms: tools.store.terms, names: draft.context.names ?? [], before: ended) })
        return goesOn && fitted.hasPrefix(" ") && !CursorFit.isTechnical(text) ? "." + fitted : fitted
    }

    /// Whether a first word would have its capital in the middle of a sentence too.
    static func keepsCapital(_ word: String, in text: String, terms: [VocabularyTerm], names: [String], before: String = "") -> Bool {
        let bare = word.replacingOccurrences(of: "\u{2019}", with: "'")
        let stem = bare.hasSuffix("'s") ? String(bare.dropLast(2)) : bare
        // "Fix the page" with "Fix Last" in the Directory: only the whole name counts, and in
        // "please mark the task" not even a Mark.
        if let request = CursorFit.request(text, before: before) {
            guard request == .plain else { return false }
            let said = text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"()")) }
            return (terms.filter(\.enabled).map(\.text) + names).contains {
                let name = $0.split(separator: " ").map(String.init)
                return name.first == stem && said.starts(with: name)
            }
        }
        func isIn(_ name: String) -> Bool {
            name.split(whereSeparator: { $0.isWhitespace || $0 == "-" }).contains { $0 == stem }
        }
        if terms.contains(where: { $0.enabled && isIn($0.text) }) || names.contains(where: isIn) { return true }
        // A name in this sentence, such as "Mark" in "Mark will call".
        if ScreenNames.people(in: text).contains(where: { $0.hasPrefix(stem) }) || ScreenNames.isName(stem, startOf: text) { return true }
        // "Monday", "Italian", "Spotify": English does not know them in small letters.
        return !English.isOrdinary(stem.lowercased()) && !English.isKnownSpelling(stem.lowercased())
    }
}
