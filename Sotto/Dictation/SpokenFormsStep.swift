import Foundation

/// Things that are said but written differently, such as "new line" or
/// "double dash help". Fills `draft.spoken`, and `draft.kept` with what has to
/// come out of cleanup letter by letter.
@MainActor
enum SpokenFormsStep {
    static func run(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        guard tools.settings.isOn(.spokenForms) else { return draft }
        let result = SpokenForms.apply(draft.text, place: place(draft.context.appKind))
        // A line break on its own is a text. Nothing at all is not: then the words stay.
        guard result.text != draft.text, !result.text.isEmpty else { return draft }
        var draft = draft
        draft.spoken = result.text
        draft.kept = result.kept
        return draft
    }

    /// Where symbols are typed all day, a symbol word nearly always is one.
    nonisolated static func place(_ kind: AppKind?) -> SpokenForms.Place {
        switch kind {
        case .assistant, .code, .terminal: return .code
        default: return .prose
        }
    }
}
