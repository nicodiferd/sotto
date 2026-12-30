import Foundation

/// The cleanup model, when it is on and loaded, with the Directory terms the
/// text probably mentions. Whatever goes wrong, the text stays as it came.
@MainActor
enum CleanupStep {
    static func run(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        var draft = draft
        func skipped(_ why: DictationRun.Cleanup) -> Draft {
            draft.run.cleanup = why.rawValue
            return draft
        }
        guard tools.settings.cleanupEnabled, draft.context.profile?.cleanup != .off else { return skipped(.off) }
        // Works while the model is still loading, but never with cleanup off: then every word stays.
        if tools.settings.isOn(.cleanupTakeBack) {
            let kept = CleanupPieces.withoutTakenBack(draft.text)
            if kept != draft.text { draft.fixed = kept }
        }
        let text = draft.text
        guard tools.models.polish == .ready else { return skipped(.notReady) }
        guard text.wordCount >= 3 else {
            // "Um okay." needs no model either.
            let light = CleanupGuard.light(text)
            if tools.settings.isOn(.cleanupQuick), light != text, light.contains(where: \.isLetter) { draft.cleaned = light.prefix(1).uppercased() + light.dropFirst() }
            return skipped(.tooShort)
        }

        var plan = plan(tools.settings, draft.context)
        // A short first piece only pays when it was cleaned while the owner talked. Otherwise every cut costs time.
        if !(await tools.cleaner.isAhead) { plan.firstWords = nil }
        let terms = tools.store.terms.filter(\.enabled)
        let request = request(text, terms, draft.context, tools.settings, tools.store)
        if plan.isThree, tools.clean == nil {
            tools.onPolishing()
            switch await tools.cleaner.clean(request) {
            case .success(let bare):
                let cleaned = Cleaner.withBreaks(of: text, bare)
                draft.cleaned = cleaned
                draft.model = await tools.cleaner.loadedModelID
                draft.run.cleanup = (cleaned == text ? DictationRun.Cleanup.unchanged : .used).rawValue
            case .failure(let refusal):
                draft.refusal = refusal
                draft.run.cleanup = refusal.rawValue
            }
            return draft
        }

        var parts = parts(
            text, terms, draft.context, plan, notes: tools.settings.isOn(.peopleNotes), about: tools.settings.isOn(.aboutMe) ? tools.store.personal.about : nil)
        for index in parts.indices { parts[index].kept = (draft.kept + addresses(in: parts[index].text)).filter(parts[index].text.contains) }
        if !plan.skipsClean || !parts.allSatisfy({ CleanupPieces.isClean($0.text, glossary: $0.glossary) }) { tools.onPolishing() }
        let outcome: CleanupOutcome
        if let clean = tools.clean { outcome = await clean(request, parts, plan) } else { outcome = await tools.cleaner.run(request, parts, plan) }
        draft.run.cleanupPieces = outcome.pieces
        draft.run.cleanupEarly = outcome.early
        draft.run.cleanupPutBack = outcome.restored + outcome.mended
        draft.places = outcome.refusal == nil ? outcome.kept : []
        draft.run.cleanupFailed = outcome.refusal == nil && outcome.refusedPieces > 0 ? outcome.refusedPieces : nil
        draft.run.cleanupReasons = outcome.findings.isEmpty ? nil : Array(Set(outcome.findings.map(\.reason.rawValue))).sorted()
        if let refusal = outcome.refusal {
            draft.refusal = refusal
            draft.run.cleanup = refusal.rawValue
        } else if outcome.wasSkipped {
            draft.run.cleanup = DictationRun.Cleanup.clean.rawValue
        } else {
            draft.cleaned = outcome.text
            draft.model = await tools.cleaner.loadedModelID
            draft.run.cleanup = (outcome.text == text ? DictationRun.Cleanup.unchanged : .used).rawValue
        }
        return draft
    }

    /// Mail addresses, links and paths, also those the speech model wrote by
    /// itself. A letter more or less in one of them is another address.
    nonisolated static func addresses(in text: String) -> [String] {
        let pattern = #"[\w.+-]+@[\w-]+(?:\.[\w-]+)+|https?://[^\s,;"'`)>]+|(?<![\w/])~?/?[\w.-]+(?:/[\w.-]+)*/[\w-]+\.\w+"#
        var found: [String] = []
        var from = text.startIndex
        while let range = text.range(of: pattern, options: .regularExpression, range: from..<text.endIndex) {
            // The period behind it belongs to the sentence.
            found.append(String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".:!?")))
            from = range.upperBound
        }
        return found
    }

    /// Reads the fixed part of the prompt, after loading and when the key goes
    /// down. Nothing happens when that is done already.
    static func getReady(_ settings: AppSettings, _ models: ModelStatus, _ cleaner: Cleaner, _ context: DictationContext = DictationContext()) {
        guard settings.cleanupEnabled, context.profile?.cleanup != .off, models.polish == .ready, settings.isOn(.cleanupWarm) else { return }
        let prompt = plan(settings, context).prompt ?? CleanupPrompt(instructions: Cleaner.prompt(for: style(settings, context)))
        Task { await cleaner.warmPrompt(prompt) }
    }

    /// Cleans the sentences that are finished while the owner goes on talking.
    /// `text` is what the steps before this one made of them. The step asks for
    /// the same pieces again at the end, and only what is exactly the same is used.
    static func workAhead(_ id: String, _ text: String, _ context: DictationContext, _ settings: AppSettings, _ models: ModelStatus, _ store: Store, _ cleaner: Cleaner) {
        guard settings.cleanupEnabled, context.profile?.cleanup != .off, models.polish == .ready, settings.isOn(.cleanupEarly) else { return }
        let plan = plan(settings, context)
        guard plan.pieceWords != nil else { return }
        let takesBack = settings.isOn(.cleanupTakeBack)
        let terms = store.terms.filter(\.enabled)
        let (style, examples) = (style(settings, context), habits(settings, store))
        let notes = settings.isOn(.peopleNotes)
        let about = settings.isOn(.aboutMe) ? store.personal.about : nil
        // Everything that grows with the dictation or the Directory happens off the main thread.
        aheadWork?.cancel()
        aheadWork = Task {
            let known = ahead
            var (text, pieces) = await Task.detached { () -> (String, [CleanupPart]) in
                let text = takesBack ? CleanupPieces.withoutTakenBack(text) : text
                return (text, Cleaner.parts(text, size: plan.pieceWords, first: plan.firstWords))
            }.value
            // A piece that may still grow is not cleaned yet, see `Cleaner.isFull`.
            guard pieces.count > 1 || pieces.first.map({ $0.text.wordCount >= plan.firstWords ?? CleanupPlan.usualPiece }) == true else { return }
            let new = Set(pieces.map(\.text)).subtracting(known.keys)
            // The spell checker is asked about words it has not seen, here on the main
            // thread. The pill moves in between.
            var words: [String: Bool] = [:]
            var phrases: [String: Bool] = [:]
            var since = ContinuousClock.now
            func pause() async {
                guard ContinuousClock.now - since > .milliseconds(1) else { return }
                await Task.yield()
                since = .now
            }
            for word in new.flatMap(VocabularyText.glossaryWords) where words[word] == nil {
                words[word] = English.isEverydayWord(word)
                await pause()
            }
            if let about {
                for word in new.flatMap(Snippets.words) + about.used(.working).flatMap(Snippets.words) where phrases[word] == nil {
                    phrases[word] = English.isEveryday(word)
                    await pause()
                }
            }
            let (isWord, isPhrase) = (words, phrases)
            let made = await Task.detached { () -> [String: Ahead] in
                var made: [String: Ahead] = [:]
                for piece in new {
                    made[piece] = Ahead(
                        glossary: glossary(piece, terms, context, notes: notes) { isWord[$0] ?? false },
                        about: about.map { .init(facts: $0.relevant(to: piece) { isPhrase[$0] ?? false }, wishes: $0.used(.writing)) })
                }
                return made
            }.value
            // The recording ended meanwhile: the step does the rest, or nobody wants it any more.
            guard !Task.isCancelled else { return }
            let all = known.merging(made) { $1 }
            for index in pieces.indices {
                pieces[index].glossary = all[pieces[index].text]?.glossary ?? []
                pieces[index].about = all[pieces[index].text]?.about
            }
            // Only what is still part of the text, so nothing of an earlier dictation stays.
            ahead = all.filter { entry in pieces.contains { $0.text == entry.key } }
            await cleaner.cleanEarly(CleanupRequest(text: text, style: style, context: context, examples: examples), pieces, plan, for: id)
        }
    }

    /// What a finished piece of the dictation in progress is cleaned with. In memory only.
    /// Out of date after a change to the Directory: then the piece is cleaned again at the end.
    private struct Ahead: Sendable {
        var glossary: [String]
        var about: AboutMe.Told?
    }
    private static var ahead: [String: Ahead] = [:]
    private static var aheadWork: Task<Void, Never>?

    /// The recording ended or was thrown away.
    static func stopAhead() {
        aheadWork?.cancel()
        aheadWork = nil
        ahead = [:]
    }

    private static func habits(_ settings: AppSettings, _ store: Store) -> [CleanupRequest.Example] {
        guard settings.isOn(.cleanupHabits) else { return [] }
        return CleanupHabits.usable(store)
    }

    /// The style of the app, or the one for all.
    static func style(_ settings: AppSettings, _ context: DictationContext) -> AppSettings.CleanupStyle {
        context.style ?? context.profile?.style ?? settings.cleanupStyle
    }

    private static func request(
        _ text: String, _ terms: [VocabularyTerm], _ context: DictationContext, _ settings: AppSettings, _ store: Store
    ) -> CleanupRequest {
        CleanupRequest(
            text: text, glossary: glossary(text, terms, context, notes: settings.isOn(.peopleNotes)), style: style(settings, context),
            context: context, examples: habits(settings, store), about: settings.isOn(.aboutMe) ? store.personal.about.told(for: text) : .init())
    }

    /// How the switches say this dictation is cleaned.
    static func plan(_ settings: AppSettings, _ context: DictationContext) -> CleanupPlan {
        var plan = CleanupPlan.three
        if Trial.cleanupPrompt.side(settings, context.sides) == .b { plan.prompt = CleanupPrompt.four(style(settings, context)) }
        plan.guards = settings.isOn(.cleanupGuard)
        if settings.isOn(.cleanupPieces) {
            plan.pieceWords = CleanupPlan.usualPiece
            if settings.isOn(.cleanupEarly) { plan.firstWords = CleanupPlan.usualFirst }
        }
        plan.staysWarm = settings.isOn(.cleanupWarm)
        plan.skipsClean = settings.isOn(.cleanupQuick)
        if settings.isOn(.cleanupApps) { plan.appLine = CleanupApps.line(for: context.appKind) }
        return plan
    }

    /// Directory terms the text probably mentions, and names from the screen
    /// that sound like something in it. Spellings only, never a sentence.
    static func glossary(_ text: String, _ terms: [VocabularyTerm], _ context: DictationContext, notes: Bool = false) -> [String] {
        glossary(text, terms, context, notes: notes, isEveryday: English.isEverydayWord)
    }

    nonisolated static func glossary(
        _ text: String, _ terms: [VocabularyTerm], _ context: DictationContext, notes: Bool, isEveryday: (String) -> Bool
    ) -> [String] {
        // What hearing decided against is not offered again.
        let all = all(text, terms, context, notes: notes, isEveryday: isEveryday)
        guard !context.notMeant.isEmpty else { return all }
        let words = VocabularyText.key(text)
        return all.filter { line in
            !context.notMeant.contains { words.contains(VocabularyText.key($0.heard)) && VocabularyText.key($0.wanted) == VocabularyText.key(CleanupGuard.plainTerm(line)) }
        }
    }

    nonisolated private static func all(
        _ text: String, _ terms: [VocabularyTerm], _ context: DictationContext, notes: Bool, isEveryday: (String) -> Bool
    ) -> [String] {
        let known = VocabularyText.glossary(for: text, terms: terms, describe: true, notes: notes, isEveryday: isEveryday)
        guard let names = context.names, !names.isEmpty else { return known }
        let seen = names.map { VocabularyTerm(text: $0, aliases: [], source: .manual, fixCase: false) }
        let more = VocabularyText.glossary(for: text, terms: seen, limit: 6, isEveryday: isEveryday)
        return known + more.filter { name in !known.contains { CleanupGuard.plainTerm($0).caseInsensitiveCompare(name) == .orderedSame } }
    }

    static func parts(_ text: String, _ terms: [VocabularyTerm], _ context: DictationContext, _ plan: CleanupPlan, notes: Bool = false, about: AboutMe? = nil) -> [CleanupPart] {
        Cleaner.parts(text, size: plan.pieceWords, first: plan.firstWords).map { part in
            var part = part
            part.glossary = glossary(part.text, terms, context, notes: notes)
            part.about = about?.told(for: part.text)
            part.known = .init(names: English.names(in: part.text), notMeant: context.notMeant)
            return part
        }
    }
}
