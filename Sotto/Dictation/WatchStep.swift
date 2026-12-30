import Foundation

/// What happens to the text after the paste. Runs on the side: the next
/// dictation does not wait for it, so it may take its time.
///
/// It writes its numbers itself: several can run at once, and what another one
/// has changed in the meantime stays.
@MainActor
enum WatchStep {
    static func run(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        guard tools.settings.isOn(.cursorContext), tools.settings.isOn(.cursorLearn), let landed = draft.landed, landed.landing.isPasted,
            let outlet = OutputService.outlet.landing
        else { return draft }
        let id = draft.id
        // What a terminal shows is its output: the text cannot be told from it.
        let place = draft.context.appKind == .terminal ? nil : await PastedPlace.find(landed.text, in: landed.focus, within: 0.8)
        tools.store.updateRun(id) {
            $0.fieldReadable = place != nil
            $0.wordsPasted = landed.text.wordCount
        }
        guard let place else { return draft }
        let bundleID = draft.context.bundleID
        let outcome = await EditWatcher.watch(
            place, hasFocus: {
                guard let front = outlet.front(), draft.context.processID.map({ $0 == front }) ?? true else { return false }
                let node: FieldNode?
                if let focused = outlet.focused { node = await focused(front) } else { node = await outlet.focus(front, bundleID).node }
                return node.map { $0.isSame(as: place.node) } ?? false
            }, isCancelled: { LastPaste.isSwapped(id) })
        guard !LastPaste.isSwapped(id) else { return draft }
        tools.store.updateRun(id) {
            // Only ever more: Fix Last and the pill's own buttons may have said so already.
            if outcome.edited { $0.edited = true }
            if outcome.undone { $0.undone = true }
            $0.wordsFixed = max($0.wordsFixed ?? 0, outcome.wordsFixed)
            $0.watched = outcome.seen || outcome.edited || outcome.undone
        }
        if let text = outcome.text, !draft.isExact {
            if tools.settings.isOn(.listening) { tools.store.personal.edited(from: landed.text, to: text, heard: draft.heard) }
            if tools.settings.isOn(.aboutMe) { tools.store.personal.learnWriting(from: landed.text, to: text) }
        }
        // Sotto may have been asked not to learn while it was watching.
        guard tools.settings.isOn(.cursorLearn), !outcome.changes.isEmpty else { return draft }
        tools.store.note(outcome.changes, in: id, known: draft.heardRight, isEveryday: English.isEverydayWord).forEach(tools.onLearned)
        return draft
    }
}
