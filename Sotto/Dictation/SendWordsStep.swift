import Foundation

/// "Send it" at the very end, in the apps the owner picked. Fills
/// `draft.trimmed` before anything else works on the text.
@MainActor
enum SendWordsStep {
    static func run(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        // Corrected again later, the words are still a command. Return is not pressed again.
        let wasCommand = draft.run.sendWords == true || tools.store.runs[draft.id]?.sendWords == true
        guard wasCommand || (tools.settings.isOn(.cursorSendWords) && isPicked(draft.context.bundleID, tools.settings)),
            let trimmed = SendWords.strip(draft.text, words: draft.words)
        else { return draft }
        var draft = draft
        draft.trimmed = trimmed
        draft.run.sendWords = true
        draft.sends = !wasCommand
        return draft
    }

    static func isPicked(_ bundleID: String?, _ settings: AppSettings) -> Bool {
        bundleID.map { id in settings[.sendWordsApps].contains { $0.caseInsensitiveCompare(id) == .orderedSame } } ?? false
    }
}
