import AppKit

/// What the owner's own choices do to a dictation: the profile of the app, and
/// snippets. Wraps the steps of the other lanes and leaves them as they are.
@MainActor
enum PersonalStep {
    /// The clipboard, for snippets that ask for it. Replaced in the self test.
    /// Nil also when macOS would ask the owner first: a question in the middle
    /// of a paste takes the keyboard from the app.
    static var clipboard: () -> String? = system
    static let system: () -> String? = {
        ClipboardSnapshot.mayRead(.general) ? NSPasteboard.general.string(forType: .string) : nil
    }

    static func cleanup(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        var draft = draft
        // "Scratch that" first: what was taken back holds no snippet any more. It
        // belongs to cleanup: with cleanup off nothing is ever deleted.
        if tools.settings.isOn(.cleanupTakeBack), tools.settings.cleanupEnabled, draft.context.profile?.cleanup != .off {
            let kept = CleanupPieces.withoutTakenBack(draft.text)
            if kept != draft.text { draft.fixed = kept }
        }
        let snippets = tools.settings.isOn(.snippets) ? tools.store.personal.snippets : []
        // The whole dictation is the phrase: exactly the stored text, and no model.
        if let snippet = Snippets.whole(draft.text, snippets) {
            draft.cleaned = Snippets.dated(snippet.text)
            draft.snippets = [snippet]
            draft.isExact = true
            draft.run.cleanup = DictationRun.Cleanup.snippet.rawValue
            return draft
        }
        let before = draft.text
        let used = Snippets.inside(before, snippets)
        draft = await CleanupStep.run(draft, tools)
        // What the model was told about the owner and their people stays between the two.
        if let cleaned = draft.cleaned, AboutMe.leaks(cleaned, said: before, told: told(before, tools)) {
            draft.cleaned = nil
            draft.fixed = before
            draft.model = nil
            draft.places = []
            draft.run.cleanup = DictationRun.Cleanup.unsaid.rawValue
        }
        draft.places.removeAll { place in place.offered.map { AboutMe.leaks($0, said: place.kept, told: told(before, tools)) } ?? false }
        // A name that was only on the screen is never written down, not even as what was refused.
        draft.places.removeAll { place in place.offered.map { namesScreen($0, said: [before, draft.heard], draft.context, tools) } ?? false }
        if let profile = draft.context.profile {
            let whole = draft.text
            set(profile.finish(whole, said: draft.heard), &draft)
            draft.lostPeriod = draft.text + "." == whole
        }
        set(MailStep.run(draft.text, draft, tools), &draft)
        guard !used.isEmpty else { return draft }
        let left = Snippets.inside(draft.text, snippets)
        if left.map(\.id) != used.map(\.id) {
            // The model may leave out what the owner took back in other words
            // ("no, the office"). It may not touch a phrase that was meant, or make a new one.
            let row = Listening.row(draft.text)
            let isBroken = used.contains { snippet in !left.contains { $0.id == snippet.id } && row.contains(Listening.row(snippet.phrase)) }
            let isNew = left.contains { snippet in !used.contains { $0.id == snippet.id } }
            if isBroken || isNew || !Self.correctsItself(before) {
                draft.cleaned = nil
                draft.fixed = before
                draft.model = nil
                draft.places = []
            }
        }
        draft.snippets = Snippets.inside(draft.text, snippets)
        set(Snippets.expand(draft.text, snippets), &draft)
        return draft
    }

    private static func correctsItself(_ text: String) -> Bool {
        text.range(of: #"\b(?:no|wait|scratch|never mind|sorry|actually|i mean|rather|instead|forget)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The clipboard in its place. Called again when the text is fitted at the paste.
    static func filled(_ text: String, _ draft: Draft) -> String {
        draft.clipboard.map { Snippets.fill(text, clipboard: $0) } ?? text
    }

    private static func namesScreen(_ offered: String, said: [String], _ context: DictationContext, _ tools: DictationTools) -> Bool {
        guard let names = context.names, !names.isEmpty else { return false }
        let known = Set(said.flatMap(VocabularyText.glossaryWords) + tools.store.terms.flatMap { VocabularyText.glossaryWords($0.text) })
        return !Set(names.flatMap(VocabularyText.glossaryWords)).subtracting(known).isDisjoint(with: VocabularyText.glossaryWords(offered))
    }

    private static func told(_ text: String, _ tools: DictationTools) -> [String] {
        let about = tools.settings.isOn(.aboutMe) ? tools.store.personal.about.told(for: text) : .init()
        return about.facts + about.wishes
            + (tools.settings.isOn(.peopleNotes) ? tools.store.terms.filter { $0.enabled && $0.kind == .person }.map(\.note).filter { !$0.isEmpty } : [])
    }

    /// Changes the best text so far, whichever that is.
    private static func set(_ text: String, _ draft: inout Draft) {
        guard text != draft.text else { return }
        if draft.cleaned != nil { draft.cleaned = text } else { draft.fixed = text }
    }

    static func fit(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        var draft = draft
        // Read before the paste uses the clipboard itself.
        // Nothing to read: the mark stays, so that nobody sends a text with a hole in it.
        if draft.snippets.contains(where: { $0.text.contains(Snippets.Field.clipboard.mark) }) { draft.clipboard = clipboard() }
        draft = await FitStep.run(draft, tools)
        if draft.inserted == nil, filled(draft.text, draft) != draft.text { draft.inserted = filled(draft.text, draft) }
        return draft
    }

    static func deliver(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        let draft = await DeliverStep.run(draft, tools)
        ownMessage = draft.pasted && draft.lostPeriod && !draft.isExact
            ? OwnMessage(text: trimmed(draft.landed?.text ?? draft.inserted ?? draft.text), app: draft.context.bundleID, at: Date()) : nil
        return draft
    }

    /// Counting comes after the paste: the owner waits for the text, not for the numbers.
    static func watch(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        for snippet in draft.snippets { tools.store.personal.usedSnippet(snippet.id) }
        if tools.settings.isOn(.listening) { await tools.store.personal.count(draft.text, swaps: draft.swaps) }
        return await WatchStep.run(draft, tools)
    }

    // MARK: Two dictations in one chat message

    /// The last text that was pasted without its final period. In memory only.
    private struct OwnMessage {
        let text: String
        let app: String?
        let at: Date
    }
    private static var ownMessage: OwnMessage?

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whether what stands in front of the cursor is that text: its sentence
    /// was over, although no period shows it.
    static func followsOwnMessage(_ before: String, _ draft: Draft) -> Bool {
        guard let last = ownMessage, !last.text.isEmpty, last.app == draft.context.bundleID, Date().timeIntervalSince(last.at) < 600 else { return false }
        return trimmed(before).hasSuffix(last.text)
    }
}
