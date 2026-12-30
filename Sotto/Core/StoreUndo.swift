import Foundation

/// Deleting and joining Directory entries with a way back. A deleted entry is
/// only hidden until the undo time is over: its row and what is known of the
/// voice stay on disk until then, so a crash in between loses nothing.
extension Store {
    struct Removed: Equatable {
        var terms: [VocabularyTerm] = []
        /// What was done, for the line with the Undo button.
        var message = ""
        /// For a join: the entry that took the others in, as it was before.
        var kept: VocabularyTerm?
        var keptUse: WordUse?
        /// Goes up with every delete, so an old timer does not end a new one.
        var round = 0

        var ids: Set<String> { Set(terms.map(\.id)) }
        var isEmpty: Bool { terms.isEmpty }
    }

    static let undoSeconds = 10.0

    /// Hides the entries and offers to undo. What was deleted before goes for good.
    func removeTerms(_ ids: Set<String>) {
        let gone = terms.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        finishRemoving()
        let voice = gone.contains(where: \.knowsVoice)
        let what = gone.count == 1 ? "\u{201C}\(gone[0].text)\u{201D}" : "\(gone.count) entries"
        hide(gone, message: "Deleted \(what)\(voice ? " and what Sotto knows of the voice" : "")")
    }

    private func hide(_ gone: [VocabularyTerm], message: String, kept: VocabularyTerm? = nil, use: WordUse? = nil) {
        let round = removed.round + 1
        removed = Removed(terms: gone, message: message, kept: kept, keptUse: use, round: round)
        let ids = removed.ids
        dropTerms(ids)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.undoSeconds * 1e9))
            guard let self, self.removed.round == round else { return }
            self.finishRemoving()
        }
    }

    /// Brings back what was deleted or joined last, exactly as it was.
    func undoRemoving() {
        guard !removed.isEmpty else { return }
        let last = removed
        removed = Removed(round: last.round + 1)
        if let kept = last.kept {
            // A voice forgotten in the meantime stays forgotten.
            let isForgotten = terms.first { $0.id == kept.id }?.knowsVoice == false
            func back(_ term: VocabularyTerm) -> VocabularyTerm {
                guard isForgotten, term.knowsVoice else { return term }
                var term = term
                term.updateVoice { $0.samples = [] }
                return term
            }
            bringBack(last.terms)
            saveTerms(([kept] + last.terms).map(back))
            personal.setUse(last.keptUse, of: kept.id)
            return
        }
        bringBack(last.terms)
    }

    /// Deleted at once, as in 3.0.
    func deleteByHand(_ ids: Set<String>) {
        personal.remember(deleted: terms.filter { ids.contains($0.id) })
        deleteTerms(ids)
    }

    /// The undo time is over, or the app quits: now it is really gone.
    func finishRemoving() {
        guard !removed.isEmpty else { return }
        let last = removed
        removed = Removed(round: last.round + 1)
        guard last.kept == nil else { return deleteTerms(last.ids, forgettingVoices: false) }
        personal.remember(deleted: last.terms)
        // The voices are found through the entries.
        bringBack(last.terms)
        deleteTerms(last.ids)
    }

    /// Makes one entry of several that are the same person or thing. Names
    /// become former names of a person, so that earlier meetings stay theirs;
    /// everything else keeps its other spelling as a misheard form.
    func joinTerms(_ ids: Set<String>, into id: String) {
        guard let kept = terms.first(where: { $0.id == id }) else { return }
        let others = terms.filter { ids.contains($0.id) && $0.id != id }
        guard !others.isEmpty else { return }
        finishRemoving()
        let use = personal.uses[id]
        var whole = kept.joined(with: others)
        // A form that proved wrong for one of them is wrong for both.
        let wrong = whole.aliases.filter { form in ([kept] + others).contains { personal.isRefused(form, for: $0.text) } }
        whole.aliases.removeAll(where: wrong.contains)
        saveTerms([whole])
        wrong.forEach { personal.refuse($0, for: kept.text) }
        var joined = use ?? WordUse()
        for other in others { if let more = personal.uses[other.id] { joined.join(more) } }
        if joined != use ?? WordUse() { personal.setUse(joined, of: id) }
        let names = others.map { "\u{201C}\($0.text)\u{201D}" }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        hide(others, message: "Joined \(names) with \u{201C}\(kept.text)\u{201D}", kept: kept, use: use)
    }
}

extension VocabularyTerm {
    /// This entry with everything the others know. Their voices count as one person's.
    func joined(with others: [VocabularyTerm]) -> VocabularyTerm {
        var result = self
        for other in others {
            if result.kind == .person || other.kind == .person { result.kind = .person }
            if result.kind == .person {
                var former = result.formerNames ?? []
                for name in [other.text] + (other.formerNames ?? [])
                where SearchText.nameKey(name) != SearchText.nameKey(text) && !former.contains(where: { SearchText.nameKey($0) == SearchText.nameKey(name) }) {
                    former.append(name)
                }
                result.formerNames = former.isEmpty ? nil : former
                result.aliases = mergeAliases(result.aliases, other.aliases, excluding: text)
            } else {
                result.aliases = mergeAliases(result.aliases, [other.text] + other.aliases, excluding: text)
            }
            if result.note.isEmpty { result.note = other.note } else if !other.note.isEmpty, !result.note.localizedCaseInsensitiveContains(other.note) {
                result.note += ", " + other.note
            }
            if other.knowsVoice {
                let samples = other.voiceProfile.samples
                result.updateVoice { $0.add(samples) }
            }
            if other.isPinned { result.pinned = true }
            result.enabled = result.enabled || other.enabled
        }
        return result
    }
}
