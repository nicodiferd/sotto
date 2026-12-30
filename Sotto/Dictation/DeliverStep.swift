import Foundation

/// Clipboard and paste.
@MainActor
enum DeliverStep {
    static func run(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        // An empty text would only empty the clipboard.
        guard !(draft.inserted ?? draft.text).isEmpty else { return draft }
        var draft = draft
        let settings = tools.settings
        // What replaces a selection always looks first whether it is still there.
        guard settings.isOn(.cursorLanding) || draft.over != nil, let place = OutputService.outlet.landing else {
            if draft.over != nil {
                OutputService.copy(draft.text)
                draft.context.forgetScreen()
                return draft
            }
            draft.pasted = await OutputService.deliver(
                draft.inserted ?? draft.text, autoPaste: settings.autoPaste, isHeld: tools.isTriggerDown,
                isStopped: tools.isStopped, isNextWaiting: tools.isNextWaiting)
            draft.context.forgetScreen()
            return draft
        }
        let context = draft.context
        let target = OutputService.Target(
            processID: context.processID, bundleID: context.bundleID, keyboardID: context.keyboardID,
            mayRead: settings.isOn(.cursorContext) && ContextReader.mayRead(context.bundleID, settings), field: context.place, title: context.windowTitle)
        let id = draft.id
        let landed = await OutputService.land(
            in: target, on: place, focus: draft.focus, over: draft.over, after: settings[.afterPaste], autoPaste: settings.autoPaste,
            isHeld: tools.isTriggerDown, isStopped: tools.isStopped, isNextWaiting: tools.isNextWaiting,
            joinsOwn: !draft.isExact && settings.isOn(.cursorContext) && settings.isOn(.cursorFit),
            onLate: { [store = tools.store] landing in
                store.updateRun(id) { $0.landing = landing.rawValue }
                if landing.isPasted { store.update(id) { $0.pasted = true } }
                tools.onLate(landing)
            },
            text: { [draft] in FitStep.fit(draft.text, $0, draft, tools) })
        draft.landed = landed
        draft.focus = nil
        draft.pasted = landed.landing.isPasted
        draft.inserted = landed.text == draft.text ? nil : landed.text
        draft.run.landing = landed.landing.rawValue
        let own = Set(context.projectWords?.listen ?? [])
        if let names = context.names?.filter({ !own.contains($0) }), !names.isEmpty {
            // How many, never which.
            let said = Set(draft.text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.lowercased() })
            draft.run.namesSeen = names.count
            draft.run.namesUsed = names.filter { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).allSatisfy { said.contains($0.lowercased()) } }.count
        }
        // What was on screen was heard right when it was said: no misheard forms of anything.
        draft.heardRight = Set(((context.names ?? []) + (context.projectWords?.listen ?? [])).map(VocabularyText.key))
        if landed.landing.isPasted {
            var kept = target
            (kept.field, kept.title) = (nil, nil)
            LastPaste.keep(LastPaste(
                id: id, target: kept, landed: landed, text: landed.text, heard: draft.isEdit ? nil : heardFitted(draft, landed.focus),
                replaced: landed.focus.around.selection))
        }
        if draft.sends || tools.wantsSend() {
            draft.run.sent = await OutputService.send(after: landed, in: target, on: place, isStopped: tools.isStopped)
            if draft.run.sent == true, LastPaste.now?.id == id { LastPaste.now?.isSent = true }
        }
        draft.context.forgetScreen()
        return draft
    }

    /// The exact words, with only the spaces of the place they go to.
    private static func heardFitted(_ draft: Draft, _ focus: ContextReader.Focus) -> String {
        let heard = draft.heard
        guard let fitted = draft.inserted, !heard.isEmpty else { return heard }
        return (fitted.hasPrefix(". ") ? ". " : fitted.hasPrefix(" ") ? " " : "") + heard + (fitted.hasSuffix(" ") ? " " : "")
    }
}
